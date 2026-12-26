import LuaSandbox
import SwiftUI

/// Accumulates transitions between display ticks, including a press and release within one tick.
struct LiveCanvasInput {
    private struct Controls {
        var down: Set<String> = []
        var pressed: Set<String> = []
        var released: Set<String> = []

        mutating func set(_ name: String, down isDown: Bool) {
            if isDown {
                if down.insert(name).inserted { pressed.insert(name) }
            } else if down.remove(name) != nil {
                released.insert(name)
            }
        }

        mutating func sample() -> LuaValue {
            func flags(_ values: Set<String>) -> LuaValue {
                .table(LuaTable(fields: Dictionary(uniqueKeysWithValues: values.map { ($0, .bool(true)) })))
            }
            defer {
                pressed.removeAll(keepingCapacity: true)
                released.removeAll(keepingCapacity: true)
            }
            return .table(LuaTable(fields: ["down": flags(down), "pressed": flags(pressed), "released": flags(released)]))
        }
    }

    private var keys = Controls()
    private var buttons = Controls()
    #if os(macOS)
    private var keyNames: [UInt16: String] = [:]
    #endif
    var captured = false
    var position = CGPoint.zero
    var scroll = CGPoint.zero
    var modifiers: EventModifiers = []

    #if os(macOS)
    mutating func key(_ event: NSEvent, down: Bool) {
        let code = event.keyCode
        if down {
            guard keyNames[code] == nil else { return }
            let name: String
            switch code {
            case 36: name = "return"
            case 48: name = "tab"
            case 49: name = "space"
            case 51: name = "backspace"
            case 53: return
            case 117: name = "delete"
            case 123: name = "left"
            case 124: name = "right"
            case 125: name = "down"
            case 126: name = "up"
            default:
                let characters = event.charactersIgnoringModifiers?.lowercased() ?? ""
                if characters.count == 1, let ascii = characters.first?.asciiValue, (33...126).contains(ascii) {
                    name = characters
                } else {
                    name = "key\(code)"
                }
            }
            keyNames[code] = name
            keys.set(name, down: true)
        } else if let name = keyNames.removeValue(forKey: code), !keyNames.values.contains(name) {
            keys.set(name, down: false)
        }
    }
    #endif

    mutating func button(_ number: Int, down: Bool) {
        let names = ["left", "right", "middle"]
        buttons.set(names.indices.contains(number) ? names[number] : "button\(number)", down: down)
    }

    mutating func sample() -> LuaValue {
        defer { scroll = .zero }
        return .table(LuaTable(fields: [
            "captured": .bool(captured),
            "keys": keys.sample(),
            "buttons": buttons.sample(),
            "x": .number(position.x), "y": .number(position.y),
            "scrollX": .number(scroll.x), "scrollY": .number(scroll.y),
            "shift": .bool(modifiers.contains(.shift)),
            "control": .bool(modifiers.contains(.control)),
            "option": .bool(modifiers.contains(.option)),
            "command": .bool(modifiers.contains(.command)),
        ]))
    }
}
