import Foundation
import IOKit.hid

public protocol WacomHIDDelegate: AnyObject, Sendable {
    func hidDidConnect(spec: TabletSpec)
    func hidDidDisconnect()
    func hidDidReceivePenPadReport(_ report: [UInt8])
    func hidDidReceiveTouchReport(_ report: [UInt8])
}

/// Manages USB HID communication with Wacom Intuos5 / Intuos Pro Gen 1 (0x056a) on a dedicated real-time runloop thread.
/// Opens vendor interfaces 0xFF0D (Pen/Pad/LEDs) and 0xFF00 (Multi-Touch) directly without needing Input Monitoring on mouse fallback 0x0001.
public final class WacomHIDManager: @unchecked Sendable {
    private static let penPadUsagePage = 0xFF0D
    private static let touchUsagePage = 0xFF00

    public weak var delegate: WacomHIDDelegate?

    private var hidThread: Thread?
    private var runLoop: CFRunLoop?
    private var manager: IOHIDManager?

    private var penPadDevice: IOHIDDevice?
    private var touchDevice: IOHIDDevice?
    private var activeSpec: TabletSpec?

    private var penPadBuffer = [UInt8](repeating: 0, count: 64)
    private var touchBuffer = [UInt8](repeating: 0, count: 64)

    private var desiredLEDMode: Int = 0
    private var desiredLEDBrightness: LEDBrightness = .medium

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

    public func setTouchRingLED(modeIndex: Int, brightness: LEDBrightness) {
        lock.lock()
        desiredLEDMode = modeIndex & 0x03
        desiredLEDBrightness = brightness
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

        // Match only Wacom vendor interfaces 0xFF0D (Pen/Pad) and 0xFF00 (Touch) for supported PIDs
        var matchingArray: [[String: Any]] = []
        for pid in TabletSpec.supportedTablets.keys {
            matchingArray.append([
                kIOHIDVendorIDKey as String: TabletSpec.wacomVendorID,
                kIOHIDProductIDKey as String: pid,
                kIOHIDPrimaryUsagePageKey as String: Self.penPadUsagePage
            ])
            matchingArray.append([
                kIOHIDVendorIDKey as String: TabletSpec.wacomVendorID,
                kIOHIDProductIDKey as String: pid,
                kIOHIDPrimaryUsagePageKey as String: Self.touchUsagePage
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

        // Process any devices already attached
        if let devices = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice> {
            for dev in devices {
                handleDeviceMatched(dev)
            }
        }

        CFRunLoopRun()
    }

    private func teardownOnHIDThread() {
        if let dev = penPadDevice {
            IOHIDDeviceClose(dev, IOOptionBits(kIOHIDOptionsTypeNone))
            penPadDevice = nil
        }
        if let dev = touchDevice {
            IOHIDDeviceClose(dev, IOOptionBits(kIOHIDOptionsTypeNone))
            touchDevice = nil
        }
        if let mgr = manager {
            if let rl = runLoop {
                IOHIDManagerUnscheduleFromRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)
            }
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            manager = nil
        }
        activeSpec = nil
    }

    private func handleDeviceMatched(_ device: IOHIDDevice) {
        let pid = (IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int) ?? 0
        let usagePage = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? Int) ?? 0
        guard let spec = TabletSpec.spec(forProductID: pid) else { return }
        guard let rl = runLoop else { return }

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        if usagePage == Self.penPadUsagePage {
            guard penPadDevice !== device else { return }
            let openRes = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
            guard openRes == kIOReturnSuccess else { return }

            penPadDevice = device
            activeSpec = spec

            // Switch tablet from generic mouse mode into Wacom Native Pen+Pad+Touch mode
            sendWacomModeSwitch(to: device)
            applyLEDOnHIDThread()

            IOHIDDeviceScheduleWithRunLoop(device, rl, CFRunLoopMode.defaultMode.rawValue)
            penPadBuffer.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                IOHIDDeviceRegisterInputReportCallback(device, base, buf.count, { context, _, _, _, _, report, reportLength in
                    guard let context, reportLength > 0 else { return }
                    let me = Unmanaged<WacomHIDManager>.fromOpaque(context).takeUnretainedValue()
                    let bytes = Array(UnsafeBufferPointer(start: report, count: reportLength))
                    me.delegate?.hidDidReceivePenPadReport(bytes)
                }, selfPtr)
            }
            delegate?.hidDidConnect(spec: spec)
        } else if usagePage == Self.touchUsagePage {
            guard touchDevice !== device else { return }
            let openRes = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
            guard openRes == kIOReturnSuccess else { return }

            touchDevice = device
            IOHIDDeviceScheduleWithRunLoop(device, rl, CFRunLoopMode.defaultMode.rawValue)
            touchBuffer.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                IOHIDDeviceRegisterInputReportCallback(device, base, buf.count, { context, _, _, _, _, report, reportLength in
                    guard let context, reportLength > 0 else { return }
                    let me = Unmanaged<WacomHIDManager>.fromOpaque(context).takeUnretainedValue()
                    let bytes = Array(UnsafeBufferPointer(start: report, count: reportLength))
                    me.delegate?.hidDidReceiveTouchReport(bytes)
                }, selfPtr)
            }
        }
    }

    private func handleDeviceRemoved(_ device: IOHIDDevice) {
        var didLosePrimary = false
        if penPadDevice === device {
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
            penPadDevice = nil
            didLosePrimary = true
        }
        if touchDevice === device {
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
            touchDevice = nil
        }
        if didLosePrimary {
            activeSpec = nil
            delegate?.hidDidDisconnect()
        }
    }

    private func reinitializeModeAndLEDsOnHIDThread() {
        if let dev = penPadDevice {
            sendWacomModeSwitch(to: dev)
            applyLEDOnHIDThread()
        } else if let mgr = manager, let devices = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice> {
            for dev in devices {
                handleDeviceMatched(dev)
            }
        }
    }

    private func sendWacomModeSwitch(to device: IOHIDDevice) {
        // Feature Report 0x02, payload [0x02, 0x02] enables Wacom native tablet protocol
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
        guard let dev = penPadDevice else { return }
        lock.lock()
        let mode = UInt8(desiredLEDMode & 0x03)
        let lum = desiredLEDBrightness.hardwareValue
        lock.unlock()

        // Per Linux wacom_led_control for INTUOS5S..INTUOS5L / Intuos Pro Gen 1:
        // Report ID 0x20, 9 bytes total:
        // buf[0] = 0x20
        // buf[1] = (crop_lum << 4) | (ring_lum << 2) | ring_led
        var buf: [UInt8] = [0x20, (lum << 2) | mode, 0, 0, 0, 0, 0, 0, 0]
        _ = IOHIDDeviceSetReport(dev, kIOHIDReportTypeFeature, 0x20, &buf, buf.count)
    }
}
