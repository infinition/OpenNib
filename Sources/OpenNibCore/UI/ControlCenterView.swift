import SwiftUI
import AppKit
import UniformTypeIdentifiers

public enum ControlTab: String, CaseIterable, Identifiable {
    case overview
    case pen
    case ghostPen
    case pad
    case touch
    case profiles

    public var id: String { rawValue }

    public var icon: String {
        switch self {
        case .overview: return "rectangle.3.group"
        case .pen: return "pencil.tip"
        case .ghostPen: return "pencil.and.outline"
        case .pad: return "dial.medium"
        case .touch: return "hand.draw"
        case .profiles: return "square.stack.3d.up"
        }
    }

    public var titleKey: String {
        switch self {
        case .overview: return "tab.overview"
        case .pen: return "tab.pen"
        case .ghostPen: return "tab.ghost_pen"
        case .pad: return "tab.pad"
        case .touch: return "tab.touch"
        case .profiles: return "tab.profiles"
        }
    }
}

public struct ControlCenterView: View {
    let controller: DriverController
    @ObservedObject var telemetry: LiveTelemetry
    @ObservedObject var l10n: L10n = .shared

    @State private var selectedTab: ControlTab = .overview
    @State private var config: DriverConfig
    @State private var editingProfileID: UUID
    @State private var clearCanvasTrigger: Int = 0
    @State private var previewGhostPenEraser: Bool = false

    public init(controller: DriverController, initialTab: ControlTab = .overview) {
        self.controller = controller
        self.telemetry = controller.telemetry
        self._selectedTab = State(initialValue: initialTab)
        let cfg = controller.currentConfig()
        self._config = State(initialValue: cfg)
        self._editingProfileID = State(initialValue: controller.currentProfile().id)
    }

    private var editingProfileIndex: Int {
        config.profiles.firstIndex(where: { $0.id == editingProfileID }) ?? 0
    }

    private var editingProfile: AppProfile {
        config.profiles[editingProfileIndex]
    }

    public var body: some View {
        NavigationSplitView {
            List(ControlTab.allCases, selection: $selectedTab) { tab in
                Label(l10n.t(tab.titleKey), systemImage: tab.icon)
                    .tag(tab)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 155, ideal: 185, max: 230)
        } detail: {
            VStack(spacing: 0) {
                headerBar
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch selectedTab {
                        case .overview: overviewTab
                        case .pen: penTab
                        case .ghostPen: ghostPenTab
                        case .pad: padTab
                        case .touch: touchTab
                        case .profiles: profilesTab
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(minWidth: 680, minHeight: 520)
        .onChange(of: telemetry.activeProfileID) { _, newID in
            if config.profiles.contains(where: { $0.id == newID }) {
                editingProfileID = newID
            }
        }
        .onChange(of: telemetry.configRevision) { _, _ in
            config = controller.currentConfig()
        }
    }

    // MARK: - Top Header Bar

    private var headerBar: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(telemetry.isConnected ? Color.green : Color.orange)
                .frame(width: 10, height: 10)
            Text(telemetry.isConnected ? telemetry.connectedSpec.modelName : l10n.t("overview.disconnected"))
                .font(.headline)
                .lineLimit(1)
            Spacer()

            Picker(l10n.t("overview.active_profile"), selection: $editingProfileID) {
                ForEach(config.profiles) { prof in
                    Text(prof.displayName(l10n: l10n)).tag(prof.id)
                }
            }
            .frame(maxWidth: 230)
            .onChange(of: editingProfileID) { _, newID in
                controller.selectProfile(id: newID)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    // MARK: - Tab 1: Overview + Live Visualizer + Drawing Test Canvas

    private var overviewTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !telemetry.accessibilityGranted {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.title2)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(l10n.t("overview.permissions_title"))
                            .font(.headline)
                        Text(l10n.t("overview.permissions_desc"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            Button(l10n.t("overview.open_accessibility")) {
                                controller.refreshPermissions(prompt: true)
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            Button(l10n.t("overview.recheck_permissions")) {
                                controller.refreshPermissions(prompt: false)
                            }
                        }
                    }
                    Spacer()
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.orange.opacity(0.45), lineWidth: 1))
            }

            // Hardware status grid
            GroupBox(l10n.t("overview.device_section")) {
                VStack(spacing: 8) {
                    infoRow(l10n.t("overview.model"), telemetry.connectedSpec.modelName)
                    infoRow(l10n.t("overview.status"), telemetry.isConnected ? l10n.t("overview.connected") : l10n.t("overview.disconnected"))
                    if telemetry.isConnected {
                        let connKey = telemetry.transport == .wireless ? "overview.connection.wireless" : "overview.connection.usb"
                        infoRow(l10n.t("overview.connection"), l10n.t(connKey))
                    }
                    if let pct = telemetry.batteryPercent {
                        let batKey = telemetry.isCharging ? "overview.battery.charging" : "overview.battery.value"
                        infoRow(l10n.t("overview.battery"), l10n.t(batKey, ["percent": "\(pct)"]))
                    }
                    infoRow(l10n.t("overview.resolution"), "\(l10n.formatInteger(telemetry.connectedSpec.xMax)) x \(l10n.formatInteger(telemetry.connectedSpec.yMax))")
                    infoRow(l10n.t("overview.pressure_levels"), l10n.formatInteger(telemetry.connectedSpec.pressureMax + 1))

                    Divider()

                    Toggle(l10n.t("overview.battery_alert_enabled"), isOn: Binding(
                        get: { config.lowBatteryAlertEnabled },
                        set: { v in mutateConfig { $0.lowBatteryAlertEnabled = v } }
                    ))
                    if config.lowBatteryAlertEnabled {
                        sliderRow(
                            title: l10n.t("overview.battery_alert_threshold", ["percent": "\(config.lowBatteryThresholdPercent)"]),
                            value: Binding(
                                get: { Double(config.lowBatteryThresholdPercent) },
                                set: { v in mutateConfig { $0.lowBatteryThresholdPercent = Int(v) } }
                            ),
                            range: 5...40,
                            valueText: "\(config.lowBatteryThresholdPercent)%"
                        )
                    }

                    HStack {
                        Text(l10n.t("overview.language"))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: Binding(
                            get: { config.language },
                            set: { newLang in
                                mutateConfig { $0.language = newLang }
                            }
                        )) {
                            Text(l10n.t("overview.language.system")).tag(AppLanguage.system)
                            Text(l10n.t("overview.language.fr")).tag(AppLanguage.fr)
                            Text(l10n.t("overview.language.en")).tag(AppLanguage.en)
                        }
                        .labelsHidden()
                        .frame(width: 150)
                    }
                }
                .padding(6)
            }

            // Live Visualizer
            GroupBox(l10n.t("overview.live_visualizer")) {
                VStack(alignment: .leading, spacing: 10) {
                    let labels = editingProfile.pad.expressKeys.map { $0.shortHUDLabel(l10n: l10n) }
                    LiveTabletCanvas(telemetry: telemetry, keyLabels: labels)
                        .frame(height: 210)

                    HStack(spacing: 14) {
                        Text(telemetry.penInProximity
                             ? l10n.t("overview.pen_in_range", ["tool": l10n.t(telemetry.toolKind.l10nKey)])
                             : l10n.t("overview.pen_out_range"))
                            .font(.caption)
                        Spacer()
                        Text(l10n.plural("overview.fingers", count: telemetry.activeTouchPoints.count))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(l10n.t("overview.packet_rate", ["rate": "\(telemetry.packetRateHz)"]))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    // Live pressure bar
                    HStack(spacing: 10) {
                        ProgressView(value: telemetry.curvedPressure, total: 1.0)
                            .progressViewStyle(.linear)
                        Text(l10n.t("pen.pressure_live", [
                            "raw": "\(telemetry.rawPressure)",
                            "max": "\(telemetry.connectedSpec.pressureMax)",
                            "percent": "\(Int((telemetry.curvedPressure * 100).rounded()))"
                        ]))
                        .font(.caption.monospacedDigit())
                        .frame(minWidth: 170, alignment: .trailing)
                    }
                }
                .padding(6)
            }

            // Native Test Drawing Pad
            GroupBox(l10n.t("overview.test_canvas")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(l10n.t("overview.test_canvas_hint"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(l10n.t("overview.clear_canvas")) {
                            clearCanvasTrigger += 1
                        }
                        .controlSize(.small)
                    }
                    TestDrawingCanvas(clearTrigger: $clearCanvasTrigger)
                        .frame(height: 170)
                }
                .padding(6)
            }
        }
    }

    // MARK: - Tab 2: Stylus (Pen)

    private var penTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox(l10n.t("pen.mapping_section")) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker(l10n.t("pen.tracking_mode"), selection: profileBinding(\.pen.trackingMode)) {
                        Text(l10n.t("pen.tracking.absolute")).tag(PenTrackingMode.absolute)
                        Text(l10n.t("pen.tracking.relative")).tag(PenTrackingMode.relative)
                    }
                    .pickerStyle(.segmented)

                    if editingProfile.pen.trackingMode == .relative {
                        sliderRow(
                            title: l10n.t("pen.relative_speed"),
                            value: profileBinding(\.pen.relativeSpeed),
                            range: 0.4...3.0,
                            valueText: l10n.formatDecimal(editingProfile.pen.relativeSpeed, decimals: 2)
                        )
                    }

                    let displays = CoordinateMapper.connectedDisplays()
                    Picker(l10n.t("pen.display"), selection: profileBinding(\.pen.displayTarget)) {
                        Text(l10n.t("pen.display.main")).tag(DisplayTarget.main)
                        if displays.count > 1 {
                            Text(l10n.t("pen.display.all")).tag(DisplayTarget.all)
                            ForEach(displays) { d in
                                Text(l10n.t("pen.display.index", [
                                    "index": "\(d.index)",
                                    "width": "\(Int(d.bounds.width))",
                                    "height": "\(Int(d.bounds.height))"
                                ])).tag(DisplayTarget.displayID(d.id))
                            }
                        }
                    }

                    Toggle(l10n.t("pen.force_proportions"), isOn: profileBinding(\.pen.forceProportions))
                    Toggle(l10n.t("pen.left_handed"), isOn: profileBinding(\.pen.leftHanded))
                    Toggle(l10n.t("pen.emit_tablet_pointer"), isOn: profileBinding(\.pen.emitTabletPointerEvents))

                    sliderRow(
                        title: l10n.t("pen.smoothing"),
                        value: profileBinding(\.pen.smoothing),
                        range: 0.0...0.6,
                        valueText: "\(Int(editingProfile.pen.smoothing * 100))%"
                    )

                    sliderRow(
                        title: l10n.t("pen.precision_scale"),
                        value: profileBinding(\.pen.precisionScale),
                        range: 0.15...0.75,
                        valueText: "\(Int(editingProfile.pen.precisionScale * 100))%"
                    )

                    if editingProfile.pen.trackingMode == .absolute {
                        Divider()

                        Text(l10n.t("pen.area_editor_hint"))
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        let targetRect = CoordinateMapper.targetBounds(for: editingProfile.pen.displayTarget)
                        let sAspect = targetRect.height > 0 ? Double(targetRect.width / targetRect.height) : 1.6
                        let tAspect = Double(telemetry.connectedSpec.xMax) / Double(max(1, telemetry.connectedSpec.yMax))

                        HStack(alignment: .center, spacing: 14) {
                            ActiveAreaEditorView(
                                area: profileBinding(\.pen.activeArea),
                                tabletAspect: tAspect,
                                screenAspect: sAspect,
                                forceProportions: editingProfile.pen.forceProportions
                            )
                            VStack(alignment: .leading, spacing: 6) {
                                Text("\(l10n.t("pen.area_x")): \(Int(editingProfile.pen.activeArea.x * 100))%")
                                    .font(.caption.monospacedDigit())
                                Text("\(l10n.t("pen.area_y")): \(Int(editingProfile.pen.activeArea.y * 100))%")
                                    .font(.caption.monospacedDigit())
                                Text("\(l10n.t("pen.area_w")): \(Int(editingProfile.pen.activeArea.width * 100))%")
                                    .font(.caption.monospacedDigit())
                                Text("\(l10n.t("pen.area_h")): \(Int(editingProfile.pen.activeArea.height * 100))%")
                                    .font(.caption.monospacedDigit())
                                Button(l10n.t("pen.reset_area")) {
                                    mutateEditingProfile { $0.pen.activeArea = .full }
                                }
                                .controlSize(.small)
                                .padding(.top, 4)
                            }
                            Spacer()
                        }
                    }
                }
                .padding(8)
            }

            GroupBox(l10n.t("pen.pressure_section")) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker(l10n.t("pen.pressure_preset"), selection: Binding(
                        get: { editingProfile.pen.pressure.preset },
                        set: { preset in
                            mutateEditingProfile { $0.pen.pressure.applyPreset(preset) }
                        }
                    )) {
                        Text(l10n.t("pen.pressure_preset.soft")).tag(PressurePreset.soft)
                        Text(l10n.t("pen.pressure_preset.normal")).tag(PressurePreset.normal)
                        Text(l10n.t("pen.pressure_preset.firm")).tag(PressurePreset.firm)
                        Text(l10n.t("pen.pressure_preset.custom")).tag(PressurePreset.custom)
                    }
                    .pickerStyle(.segmented)

                    PressureCurveView(
                        settings: editingProfile.pen.pressure,
                        liveRawNormalized: Double(telemetry.rawPressure) / Double(max(1, telemetry.connectedSpec.pressureMax)),
                        liveCurved: telemetry.curvedPressure
                    )

                    sliderRow(
                        title: l10n.t("pen.pressure_gamma"),
                        value: Binding(
                            get: { editingProfile.pen.pressure.gamma },
                            set: { v in
                                mutateEditingProfile {
                                    $0.pen.pressure.gamma = v
                                    $0.pen.pressure.preset = .custom
                                }
                            }
                        ),
                        range: 0.35...2.5,
                        valueText: l10n.formatDecimal(editingProfile.pen.pressure.gamma, decimals: 2)
                    )

                    sliderRow(
                        title: l10n.t("pen.pressure_threshold"),
                        value: Binding(
                            get: { editingProfile.pen.pressure.threshold },
                            set: { v in
                                mutateEditingProfile {
                                    $0.pen.pressure.threshold = v
                                    $0.pen.pressure.preset = .custom
                                }
                            }
                        ),
                        range: 0.0...0.15,
                        valueText: "\(Int(editingProfile.pen.pressure.threshold * 100))%"
                    )

                    sliderRow(
                        title: l10n.t("pen.pressure_max"),
                        value: Binding(
                            get: { editingProfile.pen.pressure.maxClamp },
                            set: { v in
                                mutateEditingProfile {
                                    $0.pen.pressure.maxClamp = v
                                    $0.pen.pressure.preset = .custom
                                }
                            }
                        ),
                        range: 0.5...1.0,
                        valueText: "\(Int(editingProfile.pen.pressure.maxClamp * 100))%"
                    )
                }
                .padding(8)
            }

            GroupBox(l10n.t("pen.buttons_section")) {
                VStack(alignment: .leading, spacing: 10) {
                    ActionEditorRow(title: l10n.t("pen.lower_button"), action: profileBinding(\.pen.lowerButton))
                    ActionEditorRow(title: l10n.t("pen.upper_button"), action: profileBinding(\.pen.upperButton))
                    Toggle(l10n.t("pen.hover_click"), isOn: profileBinding(\.pen.hoverClick))
                    Picker(l10n.t("pen.eraser_action"), selection: profileBinding(\.pen.eraserBehavior)) {
                        Text(l10n.t("pen.eraser_native")).tag(EraserBehavior.nativeEraser)
                        Text(l10n.t("pen.eraser_right_click")).tag(EraserBehavior.rightClick)
                        Text(l10n.t("pen.eraser_disabled")).tag(EraserBehavior.disabled)
                    }
                }
                .padding(8)
            }
        }
    }

    // MARK: - Tab 2b: Ghost Pen (Virtual On-Screen Stylus)

    private var ghostPenTab: some View {
        let gp = config.ghostPen
        let spec = telemetry.connectedSpec
        let tiltBadgeColor: Color = {
            switch telemetry.ghostPenTiltStatus {
            case .active: return .green
            case .waiting: return .secondary
            case .manualOverride: return .accentColor
            case .unavailableHardware, .unavailableSignal: return .orange
            }
        }()
        let tiltStatusText: String = {
            switch telemetry.ghostPenTiltStatus {
            case .active: return l10n.t("ghostpen.compat.tilt_active")
            case .waiting: return l10n.t("ghostpen.compat.tilt_waiting")
            case .manualOverride: return l10n.t("ghostpen.compat.tilt_manual")
            case .unavailableHardware: return l10n.t("ghostpen.compat.tilt_no_hw")
            case .unavailableSignal: return l10n.t("ghostpen.compat.tilt_no_signal")
            }
        }()

        return VStack(alignment: .leading, spacing: 16) {
            GroupBox(l10n.t("ghostpen.header_section")) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(isOn: ghostPenBinding(\.enabled)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(l10n.t("ghostpen.enable"))
                                .font(.headline)
                            Text(l10n.t("ghostpen.enable_desc"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Divider()

                    Toggle(isOn: ghostPenBinding(\.followSystemTablets)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(l10n.t("ghostpen.follow_system_tablets"))
                                .font(.subheadline.weight(.medium))
                            Text(l10n.t("ghostpen.follow_system_tablets_desc"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text(l10n.t("ghostpen.shortcut_hint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }

            // Preview + Hardware Compatibility (adaptive horizontal/vertical layout)
            GroupBox(l10n.t("ghostpen.preview_section")) {
                HStack(alignment: .top, spacing: 16) {
                    ghostPenPreviewColumn(gp: gp)
                        .frame(minWidth: 230, idealWidth: 270, maxWidth: 310)
                    ghostPenCompatibilityColumn(gp: gp, spec: spec, tiltStatusText: tiltStatusText, tiltBadgeColor: tiltBadgeColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }

            GroupBox(l10n.t("ghostpen.appearance_section")) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker(l10n.t("ghostpen.style"), selection: ghostPenBinding(\.style)) {
                        Text(l10n.t("ghostpen.style.digital")).tag(GhostPenStyle.digital)
                        Text(l10n.t("ghostpen.style.sharp")).tag(GhostPenStyle.sharp)
                        Text(l10n.t("ghostpen.style.flat")).tag(GhostPenStyle.flat)
                        Divider()
                        Text(l10n.t("ghostpen.style.apple_pencil_1")).tag(GhostPenStyle.applePencil1)
                        Text(l10n.t("ghostpen.style.apple_pencil_2")).tag(GhostPenStyle.applePencil2)
                        Text(l10n.t("ghostpen.style.apple_pencil_usbc")).tag(GhostPenStyle.applePencilUSBC)
                        Text(l10n.t("ghostpen.style.apple_pencil_pro")).tag(GhostPenStyle.applePencilPro)
                    }

                    if gp.style == .applePencilUSBC {
                        Text(l10n.t("ghostpen.apple_pencil_usbc_note"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    sliderRow(
                        title: l10n.t("ghostpen.opacity"),
                        value: ghostPenBinding(\.opacity),
                        range: 0.05...1.0,
                        valueText: "\(Int((gp.opacity * 100.0).rounded()))%"
                    )

                    sliderRow(
                        title: l10n.t("ghostpen.scale"),
                        value: ghostPenBinding(\.scale),
                        range: 0.5...3.0,
                        valueText: "\(l10n.formatDecimal(gp.scale, decimals: 1))x"
                    )

                    Toggle(l10n.t("ghostpen.manual_tilt"), isOn: ghostPenBinding(\.manualTilt))

                    if gp.manualTilt {
                        sliderRow(
                            title: l10n.t("ghostpen.manual_tilt_angle"),
                            value: ghostPenBinding(\.manualTiltAngle),
                            range: 0.0...360.0,
                            valueText: "\(Int(gp.manualTiltAngle.rounded()))°"
                        )
                    } else {
                        sliderRow(
                            title: l10n.t("ghostpen.camera_elevation"),
                            value: ghostPenBinding(\.cameraElevation),
                            range: 20.0...90.0,
                            valueText: "\(Int(gp.cameraElevation.rounded()))°"
                        )
                    }

                    Divider()

                    HStack(spacing: 20) {
                        ColorPicker(
                            l10n.t("ghostpen.fill_color"),
                            selection: Binding(
                                get: {
                                    GhostPenColorBridge.color(
                                        hex: gp.fillHex,
                                        opacity: gp.fillOpacity,
                                        fallback: GhostPenSettings.defaultFillHex
                                    )
                                },
                                set: { newColor in
                                    let parts = GhostPenColorBridge.decompose(newColor, fallbackHex: GhostPenSettings.defaultFillHex)
                                    mutateConfig {
                                        $0.ghostPen.fillHex = parts.hex
                                        $0.ghostPen.fillOpacity = parts.opacity
                                    }
                                }
                            ),
                            supportsOpacity: true
                        )

                        ColorPicker(
                            l10n.t("ghostpen.stroke_color"),
                            selection: Binding(
                                get: {
                                    GhostPenColorBridge.color(
                                        hex: gp.strokeHex,
                                        opacity: gp.strokeOpacity,
                                        fallback: GhostPenSettings.defaultStrokeHex
                                    )
                                },
                                set: { newColor in
                                    let parts = GhostPenColorBridge.decompose(newColor, fallbackHex: GhostPenSettings.defaultStrokeHex)
                                    mutateConfig {
                                        $0.ghostPen.strokeHex = parts.hex
                                        $0.ghostPen.strokeOpacity = parts.opacity
                                    }
                                }
                            ),
                            supportsOpacity: true
                        )
                        Spacer()
                    }

                    Divider()

                    Toggle(l10n.t("ghostpen.always_show"), isOn: ghostPenBinding(\.alwaysShow))
                    Toggle(l10n.t("ghostpen.show_shadow"), isOn: ghostPenBinding(\.showShadow))
                    Toggle(l10n.t("ghostpen.show_pressure_ring"), isOn: ghostPenBinding(\.showPressureRing))
                    HStack(spacing: 20) {
                        Toggle(l10n.t("ghostpen.flip_x"), isOn: ghostPenBinding(\.flipTiltX))
                        Toggle(l10n.t("ghostpen.flip_y"), isOn: ghostPenBinding(\.flipTiltY))
                        Spacer()
                    }
                }
                .padding(8)
            }

            GroupBox(l10n.t("ghostpen.motion_section")) {
                VStack(alignment: .leading, spacing: 10) {
                    sliderRow(
                        title: l10n.t("ghostpen.tilt_sensitivity"),
                        value: ghostPenBinding(\.tiltSensitivity),
                        range: 0.5...2.5,
                        valueText: "\(l10n.formatDecimal(gp.tiltSensitivity, decimals: 2))x"
                    )

                    sliderRow(
                        title: l10n.t("ghostpen.hover_tilt_tolerance"),
                        value: ghostPenBinding(\.hoverTiltTolerance),
                        range: 0.0...1.0,
                        valueText: "\(Int((gp.hoverTiltTolerance * 100.0).rounded()))%"
                    )
                    Text(l10n.t("ghostpen.hover_tilt_tolerance_hint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    sliderRow(
                        title: l10n.t("ghostpen.smoothness"),
                        value: ghostPenBinding(\.smoothness),
                        range: 0.0...1.0,
                        valueText: l10n.formatDecimal(gp.smoothness, decimals: 2)
                    )

                    sliderRow(
                        title: l10n.t("ghostpen.hover_lift"),
                        value: ghostPenBinding(\.hoverLift),
                        range: 0.0...40.0,
                        valueText: "\(Int(gp.hoverLift.rounded())) pt"
                    )
                    .disabled(!spec.supportsHoverDistance)
                    .opacity(spec.supportsHoverDistance ? 1.0 : 0.5)

                    sliderRow(
                        title: l10n.t("ghostpen.hold_ms"),
                        value: ghostPenBinding(\.holdMs),
                        range: 50.0...500.0,
                        valueText: "\(Int(gp.holdMs.rounded())) ms"
                    )

                    sliderRow(
                        title: l10n.t("ghostpen.prediction_ms"),
                        value: ghostPenBinding(\.predictionMs),
                        range: 0.0...10.0,
                        valueText: "\(l10n.formatDecimal(gp.predictionMs, decimals: 1)) ms"
                    )

                    HStack {
                        Spacer()
                        Button(l10n.t("ghostpen.reset_defaults")) {
                            let wasEnabled = config.ghostPen.enabled
                            mutateConfig {
                                var reset = GhostPenSettings()
                                reset.enabled = wasEnabled
                                $0.ghostPen = reset
                            }
                        }
                    }
                }
                .padding(8)
            }

            GroupBox(l10n.t("ghostpen.credits_section")) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(l10n.t("ghostpen.credits_text"))
                            .font(.callout)
                        if let url = URL(string: "https://github.com/iretional/ghost-pen") {
                            Link("github.com/iretional/ghost-pen", destination: url)
                                .font(.caption)
                        }
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
        }
    }

    private func ghostPenPreviewColumn(gp: GhostPenSettings) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            GhostPenPreviewView(
                settings: gp,
                telemetry: telemetry,
                isLeftHanded: editingProfile.pen.leftHanded,
                previewEraser: previewGhostPenEraser
            )
            .frame(height: 210)

            Toggle(l10n.t("ghostpen.preview_eraser"), isOn: $previewGhostPenEraser)
                .font(.caption)
                .disabled(telemetry.penInProximity)
        }
    }

    private func ghostPenCompatibilityColumn(
        gp: GhostPenSettings,
        spec: TabletSpec,
        tiltStatusText: String,
        tiltBadgeColor: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(l10n.t("ghostpen.compat.title"))
                .font(.subheadline.weight(.semibold))

            HStack(spacing: 6) {
                Circle()
                    .fill(tiltBadgeColor)
                    .frame(width: 8, height: 8)
                Text(l10n.t("ghostpen.compat.tilt_label"))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(tiltStatusText)
                    .multilineTextAlignment(.trailing)
            }
            .font(.caption)

            HStack(spacing: 6) {
                Circle()
                    .fill(spec.supportsHoverDistance ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(l10n.t("ghostpen.compat.hover_label"))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(l10n.t(spec.supportsHoverDistance ? "ghostpen.compat.supported" : "ghostpen.compat.unsupported"))
            }
            .font(.caption)

            HStack(spacing: 6) {
                Circle()
                    .fill(gp.style.supportsHardwarePressure ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(l10n.t("ghostpen.compat.pressure_label"))
                    .foregroundStyle(.secondary)
                Spacer()
                if gp.style == .applePencilUSBC {
                    Text(l10n.t("ghostpen.compat.unsupported"))
                } else {
                    Text(l10n.formatInteger(spec.pressureMax + 1))
                        .monospacedDigit()
                }
            }
            .font(.caption)

            if gp.followSystemTablets {
                HStack(spacing: 6) {
                    Circle()
                        .fill(telemetry.systemTabletActive ? Color.green : Color.secondary)
                        .frame(width: 8, height: 8)
                    Text(l10n.t("ghostpen.compat.sidecar_label"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(l10n.t(telemetry.systemTabletActive ? "ghostpen.compat.sidecar_active" : "ghostpen.compat.sidecar_listening"))
                }
                .font(.caption)
            }

            Divider()

            Toggle(l10n.t("ghostpen.auto_fallback"), isOn: ghostPenBinding(\.autoFallbackWithoutTilt))
                .font(.caption)
            Text(l10n.t("ghostpen.auto_fallback_desc"))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func ghostPenBinding<T>(_ keyPath: WritableKeyPath<GhostPenSettings, T>) -> Binding<T> {
        Binding(
            get: { config.ghostPen[keyPath: keyPath] },
            set: { newVal in
                mutateConfig { $0.ghostPen[keyPath: keyPath] = newVal }
            }
        )
    }

    // MARK: - Tab 3: ExpressKeys & Touch Ring

    private var padTab: some View {
        let keyCount = telemetry.connectedSpec.expressKeyCount
        let half = keyCount / 2
        return VStack(alignment: .leading, spacing: 16) {
            GroupBox(l10n.t("pad.express_keys", ["count": "\(keyCount)"])) {
                VStack(alignment: .leading, spacing: 10) {
                    if telemetry.connectedSpec.hasCapacitiveExpressKeys {
                        Toggle(l10n.t("pad.capacitive_hud"), isOn: profileBinding(\.pad.capacitiveHUDEnabled))
                        Toggle(l10n.t("pad.capacitive_touch_to_press"), isOn: profileBinding(\.pad.capacitiveTouchToPress))
                        Text(l10n.t("pad.capacitive_touch_to_press_hint"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if editingProfile.pad.capacitiveTouchToPress {
                            sliderRow(
                                title: l10n.t("pad.capacitive_touch_delay"),
                                value: Binding(
                                    get: { Double(editingProfile.pad.capacitiveTouchDelayMs) },
                                    set: { v in
                                        let snapped = Int((v / 10.0).rounded()) * 10
                                        mutateEditingProfile { $0.pad.capacitiveTouchDelayMs = max(0, min(250, snapped)) }
                                    }
                                ),
                                range: 0.0...250.0,
                                valueText: "\(editingProfile.pad.capacitiveTouchDelayMs) ms"
                            )
                        }
                        Divider()
                    }
                    ForEach(0..<keyCount, id: \.self) { idx in
                        let posLabel = idx < half
                            ? l10n.t("pad.key_position_top", ["index": "\(idx + 1)"])
                            : l10n.t("pad.key_position_bottom", ["index": "\(idx - half + 1)"])
                        let title = "\(l10n.t("pad.key_label", ["index": "\(idx + 1)"])) (\(posLabel))"
                        ActionEditorRow(
                            title: title,
                            action: Binding(
                                get: { idx < editingProfile.pad.expressKeys.count ? editingProfile.pad.expressKeys[idx] : .none },
                                set: { newAct in
                                    mutateEditingProfile { prof in
                                        prof.pad.ensureExpressKeyCount(keyCount)
                                        prof.pad.expressKeys[idx] = newAct
                                    }
                                }
                            )
                        )
                    }
                }
                .padding(8)
            }

            GroupBox(l10n.t("pad.ring_section")) {
                VStack(alignment: .leading, spacing: 12) {
                    Picker(l10n.t("pad.active_ring_mode"), selection: Binding(
                        get: { editingProfile.pad.activeRingModeIndex },
                        set: { idx in
                            controller.setRingMode(idx)
                            config = controller.currentConfig()
                        }
                    )) {
                        ForEach(0..<editingProfile.pad.ringModes.count, id: \.self) { idx in
                            Text("\(idx + 1): \(editingProfile.pad.ringModes[idx].displayName(l10n: l10n))").tag(idx)
                        }
                    }

                    HStack(spacing: 16) {
                        Picker(l10n.t("pad.led_brightness"), selection: profileBinding(\.pad.ledBrightness)) {
                            Text(l10n.t("pad.led.off")).tag(LEDBrightness.off)
                            Text(l10n.t("pad.led.low")).tag(LEDBrightness.low)
                            Text(l10n.t("pad.led.medium")).tag(LEDBrightness.medium)
                            Text(l10n.t("pad.led.high")).tag(LEDBrightness.high)
                        }
                        Picker(l10n.t("pad.crop_led_brightness"), selection: profileBinding(\.pad.cropLedBrightness)) {
                            Text(l10n.t("pad.led.off")).tag(LEDBrightness.off)
                            Text(l10n.t("pad.led.low")).tag(LEDBrightness.low)
                            Text(l10n.t("pad.led.medium")).tag(LEDBrightness.medium)
                            Text(l10n.t("pad.led.high")).tag(LEDBrightness.high)
                        }
                    }

                    Divider()

                    ForEach(0..<editingProfile.pad.ringModes.count, id: \.self) { idx in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("\(l10n.t("pad.ring_mode_label", ["index": "\(idx + 1)"])) - \(editingProfile.pad.ringModes[idx].displayName(l10n: l10n))")
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Stepper(
                                    "\(l10n.t("pad.ring_sensitivity")): \(editingProfile.pad.ringModes[idx].stepTicks)",
                                    value: Binding(
                                        get: { editingProfile.pad.ringModes[idx].stepTicks },
                                        set: { v in mutateEditingProfile { $0.pad.ringModes[idx].stepTicks = max(1, min(12, v)) } }
                                    ),
                                    in: 1...12
                                )
                                .font(.caption)
                            }
                            ActionEditorRow(
                                title: l10n.t("pad.ring_cw"),
                                action: Binding(
                                    get: { editingProfile.pad.ringModes[idx].clockwise },
                                    set: { act in mutateEditingProfile { $0.pad.ringModes[idx].clockwise = act } }
                                )
                            )
                            ActionEditorRow(
                                title: l10n.t("pad.ring_ccw"),
                                action: Binding(
                                    get: { editingProfile.pad.ringModes[idx].counterClockwise },
                                    set: { act in mutateEditingProfile { $0.pad.ringModes[idx].counterClockwise = act } }
                                )
                            )
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.03)))
                    }
                }
                .padding(8)
            }

            GroupBox(l10n.t("pad.radial_section")) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(l10n.t("pad.radial_hint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Divider()
                    ForEach(0..<editingProfile.pad.radialMenu.count, id: \.self) { idx in
                        ActionEditorRow(
                            title: l10n.t("pad.radial_slice", ["index": "\(idx + 1)"]),
                            action: Binding(
                                get: { editingProfile.pad.radialMenu[idx].action },
                                set: { act in mutateEditingProfile { $0.pad.radialMenu[idx].action = act } }
                            )
                        )
                    }
                }
                .padding(8)
            }
        }
    }

    // MARK: - Tab 4: Multi-Touch

    private var touchTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox(l10n.t("touch.general_section")) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(l10n.t("touch.enabled"), isOn: profileBinding(\.touch.enabled))

                    sliderRow(
                        title: l10n.t("touch.palm_rejection", ["ms": "\(editingProfile.touch.palmRejectionCooldownMs)"]),
                        value: Binding(
                            get: { Double(editingProfile.touch.palmRejectionCooldownMs) },
                            set: { v in mutateEditingProfile { $0.touch.palmRejectionCooldownMs = Int(v) } }
                        ),
                        range: 0...1000,
                        valueText: "\(editingProfile.touch.palmRejectionCooldownMs) ms"
                    )

                    sliderRow(
                        title: l10n.t("touch.pointer_speed"),
                        value: profileBinding(\.touch.pointerSpeed),
                        range: 0.4...2.5,
                        valueText: l10n.formatDecimal(editingProfile.touch.pointerSpeed, decimals: 2)
                    )

                    Toggle(l10n.t("touch.natural_scroll"), isOn: profileBinding(\.touch.naturalScrolling))
                    Toggle(l10n.t("touch.momentum"), isOn: profileBinding(\.touch.scrollMomentum))

                    sliderRow(
                        title: l10n.t("touch.scroll_speed"),
                        value: profileBinding(\.touch.scrollSpeed),
                        range: 0.3...2.5,
                        valueText: l10n.formatDecimal(editingProfile.touch.scrollSpeed, decimals: 2)
                    )
                }
                .padding(8)
            }

            GroupBox(l10n.t("touch.gestures_section")) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(l10n.t("touch.tap_to_click"), isOn: profileBinding(\.touch.tapToClick))
                    Toggle(l10n.t("touch.double_tap_drag"), isOn: profileBinding(\.touch.doubleTapDrag))
                    Toggle(l10n.t("touch.two_finger_tap_right"), isOn: profileBinding(\.touch.twoFingerTapRightClick))

                    Picker(l10n.t("touch.pinch_mode"), selection: profileBinding(\.touch.pinchZoomMode)) {
                        Text(l10n.t("touch.pinch.native")).tag(PinchZoomMode.nativeMagnify)
                        Text(l10n.t("touch.pinch.scroll_ctrl")).tag(PinchZoomMode.ctrlScroll)
                        Text(l10n.t("touch.pinch.scroll_opt")).tag(PinchZoomMode.optionScroll)
                        Text(l10n.t("touch.pinch.cmd_plus_minus")).tag(PinchZoomMode.cmdPlusMinus)
                        Text(l10n.t("touch.pinch.disabled")).tag(PinchZoomMode.disabled)
                    }

                    sliderRow(
                        title: l10n.t("touch.pinch_sensitivity"),
                        value: profileBinding(\.touch.pinchSensitivity),
                        range: 0.4...2.5,
                        valueText: l10n.formatDecimal(editingProfile.touch.pinchSensitivity, decimals: 2)
                    )

                    Toggle(l10n.t("touch.rotate_enabled"), isOn: profileBinding(\.touch.rotateEnabled))

                    sliderRow(
                        title: l10n.t("touch.rotate_sensitivity"),
                        value: profileBinding(\.touch.rotateSensitivity),
                        range: 0.4...2.5,
                        valueText: l10n.formatDecimal(editingProfile.touch.rotateSensitivity, decimals: 2)
                    )
                }
                .padding(8)
            }

            GroupBox(l10n.t("touch.multifinger_section")) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(l10n.t("touch.three_finger_drag"), isOn: profileBinding(\.touch.threeFingerDrag))
                    ActionEditorRow(title: l10n.t("touch.three_finger_tap"), action: profileBinding(\.touch.threeFingerTap))
                    if !editingProfile.touch.threeFingerDrag {
                        ActionEditorRow(title: l10n.t("touch.three_finger_up"), action: profileBinding(\.touch.threeFingerSwipeUp))
                        ActionEditorRow(title: l10n.t("touch.three_finger_down"), action: profileBinding(\.touch.threeFingerSwipeDown))
                        ActionEditorRow(title: l10n.t("touch.three_finger_left"), action: profileBinding(\.touch.threeFingerSwipeLeft))
                        ActionEditorRow(title: l10n.t("touch.three_finger_right"), action: profileBinding(\.touch.threeFingerSwipeRight))
                    }
                    ActionEditorRow(title: l10n.t("touch.four_finger_tap"), action: profileBinding(\.touch.fourFingerTap))
                }
                .padding(8)
            }
        }
    }

    // MARK: - Tab 5: Profiles

    private var profilesTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox(l10n.t("profiles.section")) {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(l10n.t("profiles.auto_switch"), isOn: Binding(
                        get: { config.autoSwitchProfiles },
                        set: { v in mutateConfig { $0.autoSwitchProfiles = v } }
                    ))

                    Divider()

                    ForEach(config.profiles) { prof in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(prof.displayName(l10n: l10n))
                                    .font(.headline)
                                if !prof.bundleIdentifiers.isEmpty {
                                    Text(prof.bundleIdentifiers.joined(separator: ", "))
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if prof.id == editingProfileID {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color.accentColor)
                            }
                            if !prof.isDefault {
                                Button(l10n.t("profiles.delete"), role: .destructive) {
                                    deleteProfile(prof.id)
                                }
                                .controlSize(.small)
                            }
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(prof.id == editingProfileID ? Color.accentColor.opacity(0.1) : Color.primary.opacity(0.03)))
                        .onTapGesture {
                            editingProfileID = prof.id
                            controller.selectProfile(id: prof.id)
                        }
                    }

                    HStack {
                        Button(l10n.t("profiles.select_app")) {
                            addAppProfileFromPanel()
                        }
                        Button(l10n.t("profiles.export")) {
                            exportConfigFromPanel()
                        }
                        Button(l10n.t("profiles.import")) {
                            importConfigFromPanel()
                        }
                        Spacer()
                        Button(l10n.t("profiles.reset_defaults"), role: .destructive) {
                            mutateConfig { $0.profiles = DriverConfig.builtInProfiles() }
                            if let first = config.profiles.first {
                                editingProfileID = first.id
                                controller.selectProfile(id: first.id)
                            }
                        }
                    }
                }
                .padding(8)
            }
        }
    }

    // MARK: - Helpers

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.body.monospacedDigit())
        }
    }

    private func sliderRow(title: String, value: Binding<Double>, range: ClosedRange<Double>, valueText: String) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .frame(minWidth: 160, alignment: .leading)
            Slider(value: value, in: range)
            Text(valueText)
                .font(.caption.monospacedDigit())
                .frame(width: 60, alignment: .trailing)
        }
    }

    private func profileBinding<T>(_ keyPath: WritableKeyPath<AppProfile, T>) -> Binding<T> {
        Binding(
            get: { editingProfile[keyPath: keyPath] },
            set: { newVal in
                mutateEditingProfile { $0[keyPath: keyPath] = newVal }
            }
        )
    }

    private func mutateEditingProfile(_ mutate: (inout AppProfile) -> Void) {
        let idx = editingProfileIndex
        mutateConfig { cfg in
            guard idx < cfg.profiles.count else { return }
            mutate(&cfg.profiles[idx])
        }
    }

    private func mutateConfig(_ mutate: (inout DriverConfig) -> Void) {
        controller.updateConfig(mutate)
        config = controller.currentConfig()
    }

    private func deleteProfile(_ id: UUID) {
        mutateConfig { cfg in
            cfg.profiles.removeAll { $0.id == id && !$0.isDefault }
        }
        if editingProfileID == id, let first = config.profiles.first {
            editingProfileID = first.id
            controller.selectProfile(id: first.id)
        }
    }

    private func addAppProfileFromPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let bundle = Bundle(url: url), let bid = bundle.bundleIdentifier else { return }
        let appName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent

        let base = config.profiles.first(where: { $0.isDefault }) ?? config.profiles[0]
        let newProfile = AppProfile(
            customName: appName,
            bundleIdentifiers: [bid],
            isDefault: false,
            pen: base.pen,
            pad: base.pad,
            touch: base.touch
        )
        mutateConfig { $0.profiles.append(newProfile) }
        editingProfileID = newProfile.id
        controller.selectProfile(id: newProfile.id)
    }

    private func exportConfigFromPanel() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "OpenNib-config.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try controller.exportConfiguration(to: url)
            controller.hudDelegate?.showToast(title: l10n.t("profiles.export_success"))
        } catch {
            controller.hudDelegate?.showToast(title: error.localizedDescription)
        }
    }

    private func importConfigFromPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try controller.importConfiguration(from: url)
            config = controller.currentConfig()
            editingProfileID = controller.currentProfile().id
            controller.hudDelegate?.showToast(title: l10n.t("profiles.import_success"))
        } catch {
            controller.hudDelegate?.showToast(title: l10n.t("profiles.import_error"))
        }
    }
}
