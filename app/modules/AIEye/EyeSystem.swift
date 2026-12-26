import AppKit
import CoreWLAN
import AILocalization

/// F3: the Mac's own switches and keys no window shows: Wi-Fi (CoreWLAN, read back after it is set) and the volume
/// (the media keys, as the keyboard sends them). Only rule steps the user said reach here; the model never picks them.
enum EyeSystem {
    static let switches: Set<String> = ["wifi"]
    static let media: Set<String> = ["volume-up", "volume-down", "mute"]

    static func title(_ name: String) -> String {
        switch name {
        case "wifi": return "Wi-Fi"
        case "volume-up": return L("볼륨 올리기", "Volume up")
        case "volume-down": return L("볼륨 낮추기", "Volume down")
        case "mute": return L("음소거", "Mute")
        default: return name
        }
    }

    @MainActor static func set(_ name: String, on: Bool) -> (done: Bool, message: String) {
        guard name == "wifi" else { return (false, L("그 스위치는 아직 못 바꿔: ", "That switch is not supported yet: ") + name) }
        guard let wifi = CWWiFiClient.shared().interface() else { return (false, L("Wi-Fi 장치를 찾지 못했어요.", "No Wi-Fi interface found.")) }
        if wifi.powerOn() == on { return (true, on ? L("Wi-Fi는 이미 켜져 있어요.", "Wi-Fi is already on.") : L("Wi-Fi는 이미 꺼져 있어요.", "Wi-Fi is already off.")) }
        do { try wifi.setPower(on) } catch {
            return (false, L("Wi-Fi를 바꾸지 못했어요: ", "Could not change Wi-Fi: ") + error.localizedDescription)
        }
        guard wifi.powerOn() == on else { return (false, L("Wi-Fi가 바뀌지 않았어요.", "Wi-Fi did not change.")) }
        return (true, on ? L("Wi-Fi를 켰어요.", "Turned Wi-Fi on.") : L("Wi-Fi를 껐어요.", "Turned Wi-Fi off."))
    }

    /// NX_KEYTYPE_SOUND_UP 0, SOUND_DOWN 1, MUTE 7 (IOKit hidsystem/ev_keymap.h).
    static func code(_ key: String) -> Int? { ["volume-up": 0, "volume-down": 1, "mute": 7][key] }
    /// A media key's down and up events: subtype 8, the key in data1's high half, 0xA down and 0xB up next to it.
    static func data(_ code: Int, down: Bool) -> Int { (code << 16) | ((down ? 0xA : 0xB) << 8) }

    @MainActor static func press(_ key: String) -> (done: Bool, message: String) {
        guard let code = code(key) else { return (false, L("그 키는 아직 못 눌러: ", "That key is not allowed yet: ") + key) }
        for down in [true, false] {
            guard let event = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                                 modifierFlags: NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00),
                                                 timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                                                 data1: data(code, down: down), data2: -1)?.cgEvent else {
                return (false, L("키를 보내지 못했어요.", "Could not send the key."))
            }
            event.post(tap: .cghidEventTap)
        }
        return (true, title(key))
    }
}
