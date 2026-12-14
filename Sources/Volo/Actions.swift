import CoreGraphics
import Foundation

typealias JSON = [String: Any]

struct Problem: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct Frame {
    let image: String
    let width: Int
    let height: Int
    let application: String
    let pid: Int32
    let display: CGDirectDisplayID
    let bounds: CGRect
    var pixels: CGImage? = nil

    var description: String {
        "Mac • \(application) • \(width)×\(height) px, origin top left."
    }

    func point(_ x: Int?, _ y: Int?) throws -> CGPoint {
        guard let x, let y, (0..<width).contains(x), (0..<height).contains(y) else {
            throw Problem("Point outside the screen.")
        }
        return CGPoint(
            x: bounds.minX + CGFloat(x) * bounds.width / CGFloat(width),
            y: bounds.minY + CGFloat(y) * bounds.height / CGFloat(height))
    }
}

struct Action: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case observe, click, doubleClick, rightClick, move, drag, scroll, key, type, open, mark, wait
    }
    let op: Kind
    var x: Int? = nil
    var y: Int? = nil
    var endX: Int? = nil
    var endY: Int? = nil
    var value: String? = nil
    var amount: Int? = nil

    static let keys: [String: (CGKeyCode, CGEventFlags)] = [
        "return": (36, []), "tab": (48, []), "escape": (53, []), "space": (49, []),
        "left": (123, []), "right": (124, []), "up": (126, []), "down": (125, []),
        "backspace": (51, []), "cmd+a": (0, .maskCommand), "cmd+l": (37, .maskCommand),
        "cmd+f": (3, .maskCommand), "cmd+t": (17, .maskCommand), "cmd+n": (45, .maskCommand),
        "cmd+z": (6, .maskCommand), "cmd+b": (11, .maskCommand), "cmd+i": (34, .maskCommand),
        "cmd+u": (32, .maskCommand), "cmd+s": (1, .maskCommand),
        "cmd+r": (15, .maskCommand), "cmd+g": (5, .maskCommand), "cmd+o": (31, .maskCommand),
        "cmd+shift+n": (45, [.maskCommand, .maskShift]), "cmd+shift+s": (1, [.maskCommand, .maskShift]),
        "cmd+[": (33, .maskCommand), "cmd+]": (30, .maskCommand),
        "cmd+up": (126, .maskCommand), "cmd+down": (125, .maskCommand),
        "shift+left": (123, .maskShift), "shift+right": (124, .maskShift),
        "shift+up": (126, .maskShift), "shift+down": (125, .maskShift),
        "shift+return": (36, .maskShift), "pageup": (116, []), "pagedown": (121, []),
        "cmd+shift+z": (6, [.maskCommand, .maskShift]), "cmd+left": (123, .maskCommand),
        "cmd+right": (124, .maskCommand), "shift+tab": (48, .maskShift),
    ]

    var annotationOnly: Bool { op == .mark || op == .wait || op == .observe }

    var description: String {
        let point = "\(x ?? 0), \(y ?? 0)"
        switch op {
        case .observe: return "Checking the screen"
        case .open: return "Open \(value ?? "")"
        case .click: return value.map { "Click “\($0)”" } ?? "Click at \(point)"
        case .doubleClick: return "Double-click at \(point)"
        case .rightClick: return "Right-click at \(point)"
        case .type: return "Type “\(value ?? "")”"
        case .key: return "Press \(value ?? "")"
        case .scroll: return "Scroll \((amount ?? 0) > 0 ? "up" : "down")"
        case .drag: return "Drag from \(point) to \(endX ?? 0), \(endY ?? 0)"
        case .mark: return value ?? "Highlight"
        case .wait: return "Wait \(amount ?? 0) ms"
        case .move: return "Move the pointer to \(point)"
        }
    }

    static func parse(_ args: JSON, frame: Frame) throws -> [Action] {
        let data = try JSONSerialization.data(withJSONObject: args["actions"] as? [JSON] ?? [])
        let list = try JSONDecoder().decode([Action].self, from: data)
        guard (1...10).contains(list.count) else { throw Problem("Invalid action sequence.") }
        for a in list {
            let text = a.value ?? ""
            switch a.op {
            case .observe: break
            case .open:
                guard list.count == 1, (1...70).contains(text.count),
                    !text.contains("/"), !text.contains(":")
                else { throw Problem("Invalid app name.") }
            case .key:
                guard keys[text] != nil else { throw Problem("Unsupported keyboard shortcut.") }
            case .type:
                guard (1...4000).contains(text.utf16.count),
                    text.rangeOfCharacter(from: .controlCharacters) == nil
                else {
                    throw Problem("Invalid text. Type one line at a time.")
                }
            case .wait:
                guard (1...2000).contains(a.amount ?? 0) else { throw Problem("Invalid wait duration.") }
            default:
                _ = try frame.point(a.x, a.y)
                if a.op == .drag { _ = try frame.point(a.endX, a.endY) }
                if a.op == .scroll {
                    guard let n = a.amount, n != 0, (-1600...1600).contains(n) else {
                        throw Problem("Invalid scroll distance.")
                    }
                }
            }
        }
        return list
    }

    static func shortcut(_ input: String) -> Action? {
        let normalized = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "open google.com", "apri google.com": return Action(op: .open, value: "Google")
        case "scroll down", "scorri giù", "scorri in basso": return Action(op: .scroll, amount: -560)
        case "scroll up", "scorri su", "scorri in alto": return Action(op: .scroll, amount: 560)
        case "new tab", "open a new tab", "open new tab", "nuova scheda", "apri una nuova scheda":
            return Action(op: .key, value: "cmd+t")
        case "right arrow", "freccia destra": return Action(op: .key, value: "right")
        case "left arrow", "freccia sinistra": return Action(op: .key, value: "left")
        case "up arrow", "freccia su": return Action(op: .key, value: "up")
        case "down arrow", "freccia giù": return Action(op: .key, value: "down")
        default:
            for prefix in ["open ", "go to ", "launch ", "apri ", "vai su "] where normalized.hasPrefix(prefix) {
                let key = String(normalized.dropFirst(prefix.count))
                if let name = Apps.names[key] ?? Apps.sites[key]?.title {
                    return Action(op: .open, value: name)
                }
            }
            return nil
        }
    }

    static var tool: JSON {
        let integer = ["type": "integer"]
        let item: JSON = [
            "type": "object", "required": ["op"], "additionalProperties": false,
            "properties": [
                "op": ["type": "string", "enum": Kind.allCases.map(\.rawValue)] as JSON,
                "x": integer, "y": integer, "endX": integer, "endY": integer, "amount": integer,
                "value": ["type": "string"],
            ] as JSON,
        ]
        return [
            "type": "function", "name": "mac_screen", "deferLoading": false,
            "description": """
            Perform 1–10 sequential actions, then see a fresh screenshot. Batch predictable steps.
            observe refreshes without input. open activates or launches an installed app.
            x,y are screenshot pixels for click, doubleClick, rightClick, move, drag, scroll, mark.
            drag also needs endX,endY. scroll amount in pixels (positive up). wait amount in ms 1–2000.
            Use value for type (one line, max 4000 UTF16), mark (brief label), open (app name only, must be sole action), key (\(keys.keys.sorted().joined(separator:", "))).
            """,
            "inputSchema": [
                "type": "object", "properties": ["actions": ["type": "array", "items": item] as JSON],
                "required": ["actions"], "additionalProperties": false,
            ] as JSON,
        ]
    }
}

enum Apps {
    static let sites: [String: (title: String, host: String)] = [
        "google": ("Google", "www.google.com"), "youtube": ("YouTube", "www.youtube.com"),
        "gmail": ("Gmail", "mail.google.com"), "google maps": ("Google Maps", "maps.google.com"),
        "google drive": ("Google Drive", "drive.google.com"), "chatgpt": ("ChatGPT", "chatgpt.com"),
    ]
    static let names = [
        "spotify": "Spotify", "whatsapp": "WhatsApp", "telegram": "Telegram", "slack": "Slack",
        "figma": "Figma", "notion": "Notion", "firefox": "Firefox", "arc": "Arc", "zoom": "zoom.us",
        "messages": "Messages", "contacts": "Contacts", "clock": "Clock", "calculator": "Calculator",
        "calendar": "Calendar", "maps": "Maps", "music": "Music", "photos": "Photos", "reminders": "Reminders",
        "preview": "Preview",
        "messaggi": "Messages", "app store": "App Store", "contatti": "Contacts", "orologio": "Clock",
        "safari": "Safari", "note": "Notes", "notes": "Notes", "finder": "Finder",
        "calcolatrice": "Calculator", "calendario": "Calendar", "mail": "Mail",
        "mappe": "Maps", "musica": "Music", "textedit": "TextEdit", "foto": "Photos",
        "google chrome": "Google Chrome", "chrome": "Google Chrome", "pages": "Pages", "numbers": "Numbers",
        "keynote": "Keynote", "promemoria": "Reminders", "anteprima": "Preview",
    ]
}
