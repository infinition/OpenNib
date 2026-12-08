import Foundation
import IOKit.hid

public struct WirelessStatus: Sendable, Equatable {
    public let isConnected: Bool
    public let pairedPID: Int
    public let batteryPercent: Int
    public let isCharging: Bool

    /// Parses Wacom Wireless Receiver status report (Interface 0xFF01, Report ID 0x80, 32 bytes).
    /// Per Linux wacom_wireless_irq:
    /// data[0] = 0x80
    /// data[1] & 0x01 = wireless tablet connected
    /// data[5] & 0x3F = battery raw (0..31 -> 0..100%), data[5] & 0x80 = charging
    /// data[6..7] = big-endian paired tablet Product ID (e.g. 0x0314 for PTH-451)
    public static func parse(_ data: UnsafeBufferPointer<UInt8>) -> WirelessStatus? {
        guard data.count >= 8, data[0] == 0x80 else { return nil }
        let connected = (data[1] & 0x01) != 0
        let pid = (Int(data[6]) << 8) | Int(data[7])
        let rawBat = Int(data[5] & 0x3F)
        let pct = max(0, min(100, (rawBat * 100) / 31))
        let charging = (data[5] & 0x80) != 0
        return WirelessStatus(isConnected: connected, pairedPID: pid, batteryPercent: pct, isCharging: charging)
    }
}

public protocol WacomHIDDelegate: AnyObject, Sendable {
    func hidDidConnect(spec: TabletSpec, transport: ConnectionTransport)
    func hidDidDisconnect()
    func hidDidUpdateWirelessBattery(percent: Int, charging: Bool)
    func hidDidReceivePenPadReport(_ report: [UInt8])
    func hidDidReceiveTouchReport(_ report: [UInt8])
}

/// Manages USB HID communication for both wired Wacom Intuos5 / Intuos Pro Gen 1 (0x056a:0x0314 etc.)
/// and the Wacom Wireless Accessory Kit 2.4 GHz USB Receiver (0x056a:0x0084) on a dedicated real-time runloop thread.
public final class WacomHIDManager: @unchecked Sendable {
    // Wired Intuos5 / Intuos Pro Gen 1 usage pages
    private static let wiredPenPadUsagePage = 0xFF0D
    // Wireless Receiver (0x0084) usage pages
    private static let wirelessMonitorUsagePage = 0xFF01
    private static let wirelessPenPadUsagePage = 0x000D
    // Shared Multi-Touch usage page (both wired and wireless)
    private static let touchUsagePage = 0xFF00

    public weak var delegate: WacomHIDDelegate?

    private var hidThread: Thread?
    private var runLoop: CFRunLoop?
    private var manager: IOHIDManager?

    // Wired interfaces
    private var wiredPenPadDevice: IOHIDDevice?
    private var wiredTouchDevice: IOHIDDevice?
    private var wiredSpec: TabletSpec?

    // Wireless receiver (0x0084) interfaces
    private var wirelessMonitorDevice: IOHIDDevice?
    private var wirelessPenPadDevice: IOHIDDevice?
    private var wirelessTouchDevice: IOHIDDevice?
    private var wirelessPairedSpec: TabletSpec?
    private var wirelessTabletOnline: Bool = false

    // Separate report buffers per active interface
    private var wiredPenPadBuf = [UInt8](repeating: 0, count: 64)
    private var wiredTouchBuf = [UInt8](repeating: 0, count: 64)
    private var wirelessMonitorBuf = [UInt8](repeating: 0, count: 64)
    private var wirelessPenPadBuf = [UInt8](repeating: 0, count: 64)
    private var wirelessTouchBuf = [UInt8](repeating: 0, count: 64)

    private var desiredLEDMode: Int = 0
    private var desiredLEDBrightness: LEDBrightness = .medium
    private var desiredCropLEDBrightness: LEDBrightness = .low

    public static func encodeLEDByte(modeIndex: Int, ringBrightness: LEDBrightness, cropBrightness: LEDBrightness) -> UInt8 {
        let mode = UInt8(modeIndex & 0x03)
        let ringLum = ringBrightness.hardwareValue & 0x03
        let cropLum = cropBrightness.hardwareValue & 0x03
        return (cropLum << 4) | (ringLum << 2) | mode
    }

    private let lock = NSLock()
    private var isRunning = false

    public init() {}

    public func start() {
        lock.lock()
        guard !isRunning else {
            lock.unlock()
            return
        }
        isRunning = true
        lock.unlock()

        let thread = Thread { [weak self] in
            self?.runHIDLoop()
        }
        thread.name = "com.infinition.IntuosProDriver.HID"
        thread.qualityOfService = .userInteractive
        hidThread = thread
        thread.start()
    }

    public func stop() {
        lock.lock()
        isRunning = false
        let rl = runLoop
        lock.unlock()

        if let rl {
            CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue) { [weak self] in
                self?.teardownOnHIDThread()
                CFRunLoopStop(rl)
            }
            CFRunLoopWakeUp(rl)
        }
    }

    public func resetConnection() {
        lock.lock()
        let rl = runLoop
        lock.unlock()
        guard let rl else { return }

        CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue) { [weak self] in
            self?.reinitializeModeAndLEDsOnHIDThread()
        }
        CFRunLoopWakeUp(rl)
    }

    public func setTouchRingLED(modeIndex: Int, brightness: LEDBrightness, cropBrightness: LEDBrightness = .low) {
        lock.lock()
        desiredLEDMode = modeIndex & 0x03
        desiredLEDBrightness = brightness
        desiredCropLEDBrightness = cropBrightness
        let rl = runLoop
        lock.unlock()

        guard let rl else { return }
        CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue) { [weak self] in
            self?.applyLEDOnHIDThread()
        }
        CFRunLoopWakeUp(rl)
    }

    // MARK: - HID Thread Lifecycle

    private func runHIDLoop() {
        let rl = CFRunLoopGetCurrent()!
        lock.lock()
        runLoop = rl
        lock.unlock()

        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        manager = mgr

        var matchingArray: [[String: Any]] = []

        // 1. Wired supported Intuos5 / Intuos Pro tablets
        for pid in TabletSpec.supportedTablets.keys {
            matchingArray.append([
                kIOHIDVendorIDKey as String: TabletSpec.wacomVendorID,
                kIOHIDProductIDKey as String: pid,
                kIOHIDPrimaryUsagePageKey as String: Self.wiredPenPadUsagePage
            ])
            matchingArray.append([
                kIOHIDVendorIDKey as String: TabletSpec.wacomVendorID,
                kIOHIDProductIDKey as String: pid,
                kIOHIDPrimaryUsagePageKey as String: Self.touchUsagePage
            ])
        }

        // 2. Wacom Wireless Accessory Kit USB Receiver (0x056a:0x0084)
        for page in [Self.wirelessMonitorUsagePage, Self.wirelessPenPadUsagePage, Self.touchUsagePage] {
            matchingArray.append([
                kIOHIDVendorIDKey as String: TabletSpec.wacomVendorID,
                kIOHIDProductIDKey as String: TabletSpec.wirelessReceiverPID,
                kIOHIDPrimaryUsagePageKey as String: page
            ])
        }

        IOHIDManagerSetDeviceMatchingMultiple(mgr, matchingArray as CFArray)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        IOHIDManagerRegisterDeviceMatchingCallback(mgr, { context, _, _, device in
            guard let context else { return }
            let me = Unmanaged<WacomHIDManager>.fromOpaque(context).takeUnretainedValue()
            me.handleDeviceMatched(device)
        }, selfPtr)

        IOHIDManagerRegisterDeviceRemovalCallback(mgr, { context, _, _, device in
            guard let context else { return }
            let me = Unmanaged<WacomHIDManager>.fromOpaque(context).takeUnretainedValue()
            me.handleDeviceRemoved(device)
        }, selfPtr)

        IOHIDManagerScheduleWithRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))

        if let devices = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice> {
            for dev in devices {
                handleDeviceMatched(dev)
            }
        }

        CFRunLoopRun()
    }

    private func teardownOnHIDThread() {
        for dev in [wiredPenPadDevice, wiredTouchDevice, wirelessMonitorDevice, wirelessPenPadDevice, wirelessTouchDevice].compactMap({ $0 }) {
            IOHIDDeviceClose(dev, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        wiredPenPadDevice = nil
        wiredTouchDevice = nil
        wiredSpec = nil
        wirelessMonitorDevice = nil
        wirelessPenPadDevice = nil
        wirelessTouchDevice = nil
        wirelessPairedSpec = nil
        wirelessTabletOnline = false

        if let mgr = manager {
            if let rl = runLoop {
                IOHIDManagerUnscheduleFromRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)
            }
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            manager = nil
        }
    }

    private func handleDeviceMatched(_ device: IOHIDDevice) {
        let pid = (IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int) ?? 0
        let usagePage = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? Int) ?? 0
        guard let rl = runLoop else { return }

        if pid == TabletSpec.wirelessReceiverPID {
            handleWirelessInterfaceMatched(device, usagePage: usagePage, runLoop: rl)
        } else if let spec = TabletSpec.spec(forProductID: pid) {
            handleWiredInterfaceMatched(device, spec: spec, usagePage: usagePage, runLoop: rl)
        }
    }

    private func handleWiredInterfaceMatched(_ device: IOHIDDevice, spec: TabletSpec, usagePage: Int, runLoop rl: CFRunLoop) {
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        if usagePage == Self.wiredPenPadUsagePage {
            guard wiredPenPadDevice !== device else { return }
            guard IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { return }

            wiredPenPadDevice = device
            wiredSpec = spec

            sendWiredWacomModeSwitch(to: device)
            applyLEDOnHIDThread()

            IOHIDDeviceScheduleWithRunLoop(device, rl, CFRunLoopMode.defaultMode.rawValue)
            wiredPenPadBuf.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                IOHIDDeviceRegisterInputReportCallback(device, base, buf.count, { context, _, _, _, _, report, len in
                    guard let context, len > 0 else { return }
                    let me = Unmanaged<WacomHIDManager>.fromOpaque(context).takeUnretainedValue()
                    let bytes = Array(UnsafeBufferPointer(start: report, count: len))
                    me.delegate?.hidDidReceivePenPadReport(bytes)
                }, selfPtr)
            }
            delegate?.hidDidConnect(spec: spec, transport: .usb)
        } else if usagePage == Self.touchUsagePage {
            guard wiredTouchDevice !== device else { return }
            guard IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { return }

            wiredTouchDevice = device
            IOHIDDeviceScheduleWithRunLoop(device, rl, CFRunLoopMode.defaultMode.rawValue)
            wiredTouchBuf.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                IOHIDDeviceRegisterInputReportCallback(device, base, buf.count, { context, _, _, _, _, report, len in
                    guard let context, len > 0 else { return }
                    let me = Unmanaged<WacomHIDManager>.fromOpaque(context).takeUnretainedValue()
                    let bytes = Array(UnsafeBufferPointer(start: report, count: len))
                    me.delegate?.hidDidReceiveTouchReport(bytes)
                }, selfPtr)
            }
        }
    }

    private func handleWirelessInterfaceMatched(_ device: IOHIDDevice, usagePage: Int, runLoop rl: CFRunLoop) {
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        if usagePage == Self.wirelessMonitorUsagePage {
            guard wirelessMonitorDevice !== device else { return }
            guard IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { return }

            wirelessMonitorDevice = device
            IOHIDDeviceScheduleWithRunLoop(device, rl, CFRunLoopMode.defaultMode.rawValue)
            wirelessMonitorBuf.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                IOHIDDeviceRegisterInputReportCallback(device, base, buf.count, { context, _, _, _, _, report, len in
                    guard let context, len > 0 else { return }
                    let me = Unmanaged<WacomHIDManager>.fromOpaque(context).takeUnretainedValue()
                    let bytes = Array(UnsafeBufferPointer(start: report, count: len))
                    me.handleWirelessStatusReport(bytes)
                }, selfPtr)
            }
        } else if usagePage == Self.wirelessPenPadUsagePage {
            guard wirelessPenPadDevice !== device else { return }
            guard IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { return }

            wirelessPenPadDevice = device
            IOHIDDeviceScheduleWithRunLoop(device, rl, CFRunLoopMode.defaultMode.rawValue)
            wirelessPenPadBuf.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                IOHIDDeviceRegisterInputReportCallback(device, base, buf.count, { context, _, _, _, _, report, len in
                    guard let context, len > 0 else { return }
                    let me = Unmanaged<WacomHIDManager>.fromOpaque(context).takeUnretainedValue()
                    let bytes = Array(UnsafeBufferPointer(start: report, count: len))
                    // If tablet streams pen/pad packets before first 0x80 heartbeat arrives, ensure connected state
                    if me.wiredPenPadDevice == nil && !me.wirelessTabletOnline {
                        me.wirelessTabletOnline = true
                        let spec = me.wirelessPairedSpec ?? .intuosProSmall
                        me.delegate?.hidDidConnect(spec: spec, transport: .wireless)
                    }
                    me.delegate?.hidDidReceivePenPadReport(bytes)
                }, selfPtr)
            }
        } else if usagePage == Self.touchUsagePage {
            guard wirelessTouchDevice !== device else { return }
            guard IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { return }

            wirelessTouchDevice = device
            IOHIDDeviceScheduleWithRunLoop(device, rl, CFRunLoopMode.defaultMode.rawValue)
            wirelessTouchBuf.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                IOHIDDeviceRegisterInputReportCallback(device, base, buf.count, { context, _, _, _, _, report, len in
                    guard let context, len > 0 else { return }
                    let me = Unmanaged<WacomHIDManager>.fromOpaque(context).takeUnretainedValue()
                    let bytes = Array(UnsafeBufferPointer(start: report, count: len))
                    me.delegate?.hidDidReceiveTouchReport(bytes)
                }, selfPtr)
            }
        }
    }

    private func handleWirelessStatusReport(_ report: [UInt8]) {
        let status = report.withUnsafeBufferPointer { WirelessStatus.parse($0) }
        guard let status else { return }

        if status.isConnected {
            let resolvedSpec = TabletSpec.spec(forProductID: status.pairedPID) ?? wirelessPairedSpec ?? .intuosProSmall
            let specChanged = (wirelessPairedSpec != resolvedSpec)
            let justCameOnline = !wirelessTabletOnline
            wirelessPairedSpec = resolvedSpec
            wirelessTabletOnline = true

            // Prefer wired transport if both USB cable and wireless dongle are plugged simultaneously
            if wiredPenPadDevice == nil {
                if justCameOnline || specChanged {
                    delegate?.hidDidConnect(spec: resolvedSpec, transport: .wireless)
                    applyLEDOnHIDThread()
                }
                delegate?.hidDidUpdateWirelessBattery(percent: status.batteryPercent, charging: status.isCharging)
            }
        } else {
            if wirelessTabletOnline {
                wirelessTabletOnline = false
                if wiredPenPadDevice == nil {
                    delegate?.hidDidDisconnect()
                }
            }
        }
    }

    private func handleDeviceRemoved(_ device: IOHIDDevice) {
        if wiredPenPadDevice === device {
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
            wiredPenPadDevice = nil
            wiredSpec = nil
            if wirelessTabletOnline, let wlSpec = wirelessPairedSpec {
                delegate?.hidDidConnect(spec: wlSpec, transport: .wireless)
                applyLEDOnHIDThread()
            } else {
                delegate?.hidDidDisconnect()
            }
        } else if wiredTouchDevice === device {
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
            wiredTouchDevice = nil
        } else if wirelessMonitorDevice === device {
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
            wirelessMonitorDevice = nil
            let wasOnline = wirelessTabletOnline
            wirelessTabletOnline = false
            wirelessPairedSpec = nil
            if wasOnline && wiredPenPadDevice == nil {
                delegate?.hidDidDisconnect()
            }
        } else if wirelessPenPadDevice === device {
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
            wirelessPenPadDevice = nil
        } else if wirelessTouchDevice === device {
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
            wirelessTouchDevice = nil
        }
    }

    private func reinitializeModeAndLEDsOnHIDThread() {
        if let dev = wiredPenPadDevice {
            sendWiredWacomModeSwitch(to: dev)
            applyLEDOnHIDThread()
        } else if wirelessMonitorDevice != nil && wirelessTabletOnline {
            applyLEDOnHIDThread()
        } else if let mgr = manager, let devices = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice> {
            for dev in devices {
                handleDeviceMatched(dev)
            }
        }
    }

    private func sendWiredWacomModeSwitch(to device: IOHIDDevice) {
        var modeReport: [UInt8] = [0x02, 0x02]
        for _ in 0..<3 {
            let res = IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, 0x02, &modeReport, modeReport.count)
            if res == kIOReturnSuccess {
                break
            }
            usleep(10_000)
        }
    }

    private func applyLEDOnHIDThread() {
        lock.lock()
        let mode = desiredLEDMode
        let lum = desiredLEDBrightness
        let cropLum = desiredCropLEDBrightness
        lock.unlock()

        let ledBits = Self.encodeLEDByte(modeIndex: mode, ringBrightness: lum, cropBrightness: cropLum)

        // Wired USB Intuos5 / Intuos Pro LED control (Report ID 0x20, 9 bytes, buf[1] = ledBits)
        if let dev = wiredPenPadDevice {
            var buf: [UInt8] = [0x20, ledBits, 0, 0, 0, 0, 0, 0, 0]
            _ = IOHIDDeviceSetReport(dev, kIOHIDReportTypeFeature, 0x20, &buf, buf.count)
            return
        }

        // Wireless Accessory Kit LED control (Interface 0xFF01, Report ID 0x03, 13 bytes, buf[4] = ledBits)
        // Per Linux wacom_led_control: get current report 0x03, set buf[0] = 0x03 and buf[4] = ledBits, then set report.
        if let wlDev = wirelessMonitorDevice, wirelessTabletOnline {
            var buf = [UInt8](repeating: 0, count: 13)
            buf[0] = 0x03
            var len = buf.count
            _ = IOHIDDeviceGetReport(wlDev, kIOHIDReportTypeFeature, 0x03, &buf, &len)
            buf[0] = 0x03
            buf[4] = ledBits
            _ = IOHIDDeviceSetReport(wlDev, kIOHIDReportTypeFeature, 0x03, &buf, buf.count)
        }
    }
}
