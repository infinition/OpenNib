import Foundation
import CoreGraphics
import Carbon.HIToolbox

public struct KeyModifierMask: OptionSet, Codable, Sendable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let command = KeyModifierMask(rawValue: 1 << 0)
    public static let shift   = KeyModifierMask(rawValue: 1 << 1)
    public static let option  = KeyModifierMask(rawValue: 1 << 2)
    public static let control = KeyModifierMask(rawValue: 1 << 3)

    public var cgEventFlags: CGEventFlags {
        // Include macOS device-dependent left-modifier masks (IOLLEvent.h) alongside generic masks
        // so both AppKit/Carbon apps and physical keyboard synthesis honor held modifiers cleanly.
        var raw: UInt64 = 0
        if contains(.command) { raw |= CGEventFlags.maskCommand.rawValue | 0x000008 }
        if contains(.shift)   { raw |= CGEventFlags.maskShift.rawValue   | 0x000002 }
        if contains(.option)  { raw |= CGEventFlags.maskAlternate.rawValue | 0x000020 }
        if contains(.control) { raw |= CGEventFlags.maskControl.rawValue | 0x000001 }
        return CGEventFlags(rawValue: raw)
    }

    public var displayString: String {
        var parts: [String] = []
        if contains(.control) { parts.append("Ctrl") }
        if contains(.option)  { parts.append("Opt") }
        if contains(.shift)   { parts.append("Shift") }
        if contains(.command) { parts.append("Cmd") }
        return parts.joined(separator: "+")
    }
}

public enum MouseButtonAction: String, Codable, CaseIterable, Sendable, Hashable {
    case left
    case right
    case middle
    case doubleLeft
}

public enum DriverSpecialAction: String, Codable, CaseIterable, Sendable, Hashable {
    case toggleTouch
    case toggleGhostPen
    case precisionMode
    case displayToggle
    case showHUD
    case radialMenu
    case missionControl
    case appExpose
    case spaceLeft
    case spaceRight
}

public enum ScrollZoomAction: String, Codable, CaseIterable, Sendable, Hashable {
    case scrollUp
    case scrollDown
    case zoomIn
    case zoomOut
}

public enum DriverAction: Codable, Sendable, Equatable, Hashable {
    case none
    case mouse(MouseButtonAction)
    case keyCombo(keyCode: UInt16, modifiers: KeyModifierMask)
    case modifierHold(KeyModifierMask)
    case scrollZoom(ScrollZoomAction)
    case special(DriverSpecialAction)

    @MainActor
    public func localizedLabel(l10n: L10n = .shared) -> String {
        switch self {
        case .none:
            return l10n.t("action.none")
        case .mouse(let btn):
            switch btn {
            case .left: return l10n.t("action.left_click")
            case .right: return l10n.t("action.right_click")
            case .middle: return l10n.t("action.middle_click")
            case .doubleLeft: return l10n.t("action.double_click")
            }
        case .keyCombo(let keyCode, let mods):
            let keyName = KeyCodeCatalog.name(for: keyCode)
            let combo = mods.isEmpty ? keyName : "\(mods.displayString)+\(keyName)"
            return l10n.t("action.key_combo", ["combo": combo])
        case .modifierHold(let mods):
            return l10n.t("action.modifier_hold", ["mods": mods.displayString])
        case .scrollZoom(let sz):
            switch sz {
            case .scrollUp: return l10n.t("action.scroll_up")
            case .scrollDown: return l10n.t("action.scroll_down")
            case .zoomIn: return l10n.t("action.zoom_in")
            case .zoomOut: return l10n.t("action.zoom_out")
            }
        case .special(let sp):
            switch sp {
            case .toggleTouch: return l10n.t("action.toggle_touch")
            case .toggleGhostPen: return l10n.t("action.toggle_ghost_pen")
            case .precisionMode: return l10n.t("action.precision_mode")
            case .displayToggle: return l10n.t("action.display_toggle")
            case .showHUD: return l10n.t("action.show_hud")
            case .radialMenu: return l10n.t("action.radial_menu")
            case .missionControl: return l10n.t("action.mission_control")
            case .appExpose: return l10n.t("action.app_expose")
            case .spaceLeft: return l10n.t("action.space_left")
            case .spaceRight: return l10n.t("action.space_right")
            }
        }
    }

    @MainActor
    public func shortHUDLabel(l10n: L10n = .shared) -> String {
        switch self {
        case .keyCombo(let keyCode, let mods):
            let keyName = KeyCodeCatalog.name(for: keyCode)
            return mods.isEmpty ? keyName : "\(mods.displayString)+\(keyName)"
        case .modifierHold(let mods):
            return mods.displayString
        default:
            return localizedLabel(l10n: l10n)
        }
    }
}

public enum KeyCodeCatalog {
    public static let keyNames: [UInt16: String] = [
        UInt16(kVK_ANSI_A): "A", UInt16(kVK_ANSI_B): "B", UInt16(kVK_ANSI_C): "C",
        UInt16(kVK_ANSI_D): "D", UInt16(kVK_ANSI_E): "E", UInt16(kVK_ANSI_F): "F",
        UInt16(kVK_ANSI_G): "G", UInt16(kVK_ANSI_H): "H", UInt16(kVK_ANSI_I): "I",
        UInt16(kVK_ANSI_J): "J", UInt16(kVK_ANSI_K): "K", UInt16(kVK_ANSI_L): "L",
        UInt16(kVK_ANSI_M): "M", UInt16(kVK_ANSI_N): "N", UInt16(kVK_ANSI_O): "O",
        UInt16(kVK_ANSI_P): "P", UInt16(kVK_ANSI_Q): "Q", UInt16(kVK_ANSI_R): "R",
        UInt16(kVK_ANSI_S): "S", UInt16(kVK_ANSI_T): "T", UInt16(kVK_ANSI_U): "U",
        UInt16(kVK_ANSI_V): "V", UInt16(kVK_ANSI_W): "W", UInt16(kVK_ANSI_X): "X",
        UInt16(kVK_ANSI_Y): "Y", UInt16(kVK_ANSI_Z): "Z",
        UInt16(kVK_ANSI_0): "0", UInt16(kVK_ANSI_1): "1", UInt16(kVK_ANSI_2): "2",
        UInt16(kVK_ANSI_3): "3", UInt16(kVK_ANSI_4): "4", UInt16(kVK_ANSI_5): "5",
        UInt16(kVK_ANSI_6): "6", UInt16(kVK_ANSI_7): "7", UInt16(kVK_ANSI_8): "8",
        UInt16(kVK_ANSI_9): "9",
        UInt16(kVK_ANSI_LeftBracket): "[", UInt16(kVK_ANSI_RightBracket): "]",
        UInt16(kVK_ANSI_Equal): "=", UInt16(kVK_ANSI_Minus): "-",
        UInt16(kVK_ANSI_Comma): ",", UInt16(kVK_ANSI_Period): ".",
        UInt16(kVK_ANSI_Slash): "/", UInt16(kVK_ANSI_Backslash): "\\",
        UInt16(kVK_ANSI_Semicolon): ";", UInt16(kVK_ANSI_Quote): "'",
        UInt16(kVK_ANSI_Grave): "`",
        UInt16(kVK_Space): "Space", UInt16(kVK_Return): "Return",
        UInt16(kVK_Tab): "Tab", UInt16(kVK_Escape): "Esc",
        UInt16(kVK_Delete): "Delete", UInt16(kVK_ForwardDelete): "FwdDel",
        UInt16(kVK_LeftArrow): "Left", UInt16(kVK_RightArrow): "Right",
        UInt16(kVK_UpArrow): "Up", UInt16(kVK_DownArrow): "Down",
        UInt16(kVK_Home): "Home", UInt16(kVK_End): "End",
        UInt16(kVK_PageUp): "PgUp", UInt16(kVK_PageDown): "PgDn",
        UInt16(kVK_F1): "F1", UInt16(kVK_F2): "F2", UInt16(kVK_F3): "F3",
        UInt16(kVK_F4): "F4", UInt16(kVK_F5): "F5", UInt16(kVK_F6): "F6",
        UInt16(kVK_F7): "F7", UInt16(kVK_F8): "F8", UInt16(kVK_F9): "F9",
        UInt16(kVK_F10): "F10", UInt16(kVK_F11): "F11", UInt16(kVK_F12): "F12"
    ]

    public static func name(for keyCode: UInt16) -> String {
        keyNames[keyCode] ?? "Key(\(keyCode))"
    }

    public static func modifierKeyCode(for single: KeyModifierMask) -> UInt16? {
        if single == .shift { return UInt16(kVK_Shift) }
        if single == .option { return UInt16(kVK_Option) }
        if single == .control { return UInt16(kVK_Control) }
        if single == .command { return UInt16(kVK_Command) }
        return nil
    }
}
