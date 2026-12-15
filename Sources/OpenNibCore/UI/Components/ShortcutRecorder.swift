import SwiftUI
import AppKit
import Carbon.HIToolbox

public struct ActionEditorRow: View {
    let title: String
    @Binding var action: DriverAction
    @ObservedObject var l10n: L10n = .shared
    @State private var isEditing = false

    public init(title: String, action: Binding<DriverAction>) {
        self.title = title
        self._action = action
    }

    public var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .frame(minWidth: 110, alignment: .leading)
            Spacer()
            Button(action.localizedLabel(l10n: l10n)) {
                isEditing.toggle()
            }
            .buttonStyle(.bordered)
            .popover(isPresented: $isEditing, arrowEdge: .trailing) {
                ActionPickerPopover(action: $action, isPresented: $isEditing)
                    .frame(width: 320)
                    .padding(14)
            }
        }
    }
}

public struct ActionPickerPopover: View {
    @Binding var action: DriverAction
    @Binding var isPresented: Bool
    @ObservedObject var l10n: L10n = .shared

    private enum Category: Int, CaseIterable {
        case none, mouse, shortcut, modifier, scroll, driver
    }

    @State private var category: Category = .none
    @State private var mouseBtn: MouseButtonAction = .left
    @State private var keyCode: UInt16 = UInt16(kVK_ANSI_Z)
    @State private var mods: KeyModifierMask = [.command]
    @State private var holdMods: KeyModifierMask = [.shift]
    @State private var scrollAct: ScrollZoomAction = .scrollUp
    @State private var specialAct: DriverSpecialAction = .toggleTouch
    @State private var isRecordingKey = false
    @State private var keyMonitor: Any?

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(l10n.t("picker.category"), selection: $category) {
                Text(l10n.t("picker.type.none")).tag(Category.none)
                Text(l10n.t("picker.type.mouse")).tag(Category.mouse)
                Text(l10n.t("picker.type.shortcut")).tag(Category.shortcut)
                Text(l10n.t("picker.type.modifier")).tag(Category.modifier)
                Text(l10n.t("picker.type.scroll")).tag(Category.scroll)
                Text(l10n.t("picker.type.driver")).tag(Category.driver)
            }
            .onChange(of: category) { _, newCat in
                applyCategory(newCat)
            }

            Divider()

            switch category {
            case .none:
                EmptyView()

            case .mouse:
                Picker("", selection: $mouseBtn) {
                    Text(l10n.t("action.left_click")).tag(MouseButtonAction.left)
                    Text(l10n.t("action.right_click")).tag(MouseButtonAction.right)
                    Text(l10n.t("action.middle_click")).tag(MouseButtonAction.middle)
                    Text(l10n.t("action.double_click")).tag(MouseButtonAction.doubleLeft)
                }
                .labelsHidden()
                .onChange(of: mouseBtn) { _, v in action = .mouse(v) }

            case .shortcut:
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        let keyName = KeyCodeCatalog.name(for: keyCode)
                        let comboStr = mods.isEmpty ? keyName : "\(mods.displayString)+\(keyName)"
                        Text(isRecordingKey ? l10n.t("picker.record_prompt") : comboStr)
                            .font(.system(.body, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08)))
                        Spacer()
                        Button(isRecordingKey ? l10n.t("picker.cancel") : l10n.t("picker.record_button")) {
                            if isRecordingKey {
                                stopRecording()
                            } else {
                                startRecording()
                            }
                        }
                    }

                    modifierCheckboxes(binding: $mods) {
                        action = .keyCombo(keyCode: keyCode, modifiers: mods)
                    }
                }

            case .modifier:
                modifierCheckboxes(binding: $holdMods) {
                    action = .modifierHold(holdMods)
                }

            case .scroll:
                Picker("", selection: $scrollAct) {
                    Text(l10n.t("action.scroll_up")).tag(ScrollZoomAction.scrollUp)
                    Text(l10n.t("action.scroll_down")).tag(ScrollZoomAction.scrollDown)
                    Text(l10n.t("action.zoom_in")).tag(ScrollZoomAction.zoomIn)
                    Text(l10n.t("action.zoom_out")).tag(ScrollZoomAction.zoomOut)
                }
                .labelsHidden()
                .onChange(of: scrollAct) { _, v in action = .scrollZoom(v) }

            case .driver:
                Picker("", selection: $specialAct) {
                    Text(l10n.t("action.toggle_touch")).tag(DriverSpecialAction.toggleTouch)
                    Text(l10n.t("action.toggle_ghost_pen")).tag(DriverSpecialAction.toggleGhostPen)
                    Text(l10n.t("action.precision_mode")).tag(DriverSpecialAction.precisionMode)
                    Text(l10n.t("action.display_toggle")).tag(DriverSpecialAction.displayToggle)
                    Text(l10n.t("action.show_hud")).tag(DriverSpecialAction.showHUD)
                    Text(l10n.t("action.radial_menu")).tag(DriverSpecialAction.radialMenu)
                    Text(l10n.t("action.mission_control")).tag(DriverSpecialAction.missionControl)
                    Text(l10n.t("action.app_expose")).tag(DriverSpecialAction.appExpose)
                    Text(l10n.t("action.space_left")).tag(DriverSpecialAction.spaceLeft)
                    Text(l10n.t("action.space_right")).tag(DriverSpecialAction.spaceRight)
                }
                .labelsHidden()
                .onChange(of: specialAct) { _, v in action = .special(v) }
            }
        }
        .onAppear { syncFromAction() }
        .onDisappear { stopRecording() }
    }

    private func modifierCheckboxes(binding: Binding<KeyModifierMask>, onChange: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            modToggle("Cmd", flag: .command, binding: binding, onChange: onChange)
            modToggle("Shift", flag: .shift, binding: binding, onChange: onChange)
            modToggle("Opt", flag: .option, binding: binding, onChange: onChange)
            modToggle("Ctrl", flag: .control, binding: binding, onChange: onChange)
        }
    }

    private func modToggle(_ title: String, flag: KeyModifierMask, binding: Binding<KeyModifierMask>, onChange: @escaping () -> Void) -> some View {
        Toggle(title, isOn: Binding(
            get: { binding.wrappedValue.contains(flag) },
            set: { isOn in
                if isOn {
                    binding.wrappedValue.insert(flag)
                } else {
                    binding.wrappedValue.remove(flag)
                }
                onChange()
            }
        ))
        .toggleStyle(.checkbox)
    }

    private func syncFromAction() {
        switch action {
        case .none:
            category = .none
        case .mouse(let btn):
            category = .mouse
            mouseBtn = btn
        case .keyCombo(let kc, let m):
            category = .shortcut
            keyCode = kc
            mods = m
        case .modifierHold(let m):
            category = .modifier
            holdMods = m
        case .scrollZoom(let sz):
            category = .scroll
            scrollAct = sz
        case .special(let sp):
            category = .driver
            specialAct = sp
        }
    }

    private func applyCategory(_ cat: Category) {
        switch cat {
        case .none: action = .none
        case .mouse: action = .mouse(mouseBtn)
        case .shortcut: action = .keyCombo(keyCode: keyCode, modifiers: mods)
        case .modifier: action = .modifierHold(holdMods)
        case .scroll: action = .scrollZoom(scrollAct)
        case .driver: action = .special(specialAct)
        }
    }

    private func startRecording() {
        stopRecording()
        isRecordingKey = true
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let kc = event.keyCode
            var m: KeyModifierMask = []
            if event.modifierFlags.contains(.command) { m.insert(.command) }
            if event.modifierFlags.contains(.shift) { m.insert(.shift) }
            if event.modifierFlags.contains(.option) { m.insert(.option) }
            if event.modifierFlags.contains(.control) { m.insert(.control) }
            keyCode = kc
            mods = m
            action = .keyCombo(keyCode: kc, modifiers: m)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        isRecordingKey = false
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}
