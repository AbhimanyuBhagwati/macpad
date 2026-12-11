import Foundation

/// Turns a dictated phrase into pointer/keyboard actions.
///
/// Dictation happens on the phone (the mic key on the iOS keyboard), so what
/// arrives here is already plain text — no speech API, no HTTPS requirement.
struct VoiceCommands {

    let injector: EventInjector

    /// Returns a short label describing what it did, or nil if nothing matched.
    func perform(_ spoken: String) -> String? {
        var phrase = spoken.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = phrase.last, ".!?,".contains(last) { phrase.removeLast() }
        guard !phrase.isEmpty else { return nil }

        // Dictate text straight through: "type hello there"
        for prefix in ["type ", "write ", "say ", "insert "] where phrase.hasPrefix(prefix) {
            let body = String(spoken.trimmingCharacters(in: .whitespacesAndNewlines)
                .dropFirst(prefix.count))
            injector.type(text: body)
            return "Typed “\(body)”"
        }

        if phrase.hasPrefix("press ") || phrase.hasPrefix("hit ") {
            let name = phrase.replacingOccurrences(of: "press ", with: "")
                .replacingOccurrences(of: "hit ", with: "")
            return pressNamedKey(name)
        }

        if phrase.hasPrefix("open ") {
            let app = String(spoken.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst(5))
            Shell.run("/usr/bin/open", ["-a", app])
            return "Opening \(app)"
        }

        if let query = ["search for ", "look up ", "find "].lazy
            .compactMap({ phrase.hasPrefix($0) ? String(phrase.dropFirst($0.count)) : nil }).first {
            injector.key("space", modifiers: ["command"])
            injector.pause(0.3)
            injector.type(text: query)
            return "Searching “\(query)”"
        }

        if let (direction, amount) = scrollRequest(in: phrase) {
            scroll(direction, amount: amount)
            return "Scrolled \(direction) ×\(Int(amount))"
        }

        if let label = simple[phrase] { return label(injector) }
        return nil
    }

    private func pressNamedKey(_ name: String) -> String? {
        let aliases = [
            "enter": "return", "return": "return", "escape": "escape", "esc": "escape",
            "tab": "tab", "space": "space", "spacebar": "space",
            "delete": "delete", "backspace": "delete", "back space": "delete",
            "up": "up", "down": "down", "left": "left", "right": "right",
            "up arrow": "up", "down arrow": "down", "left arrow": "left", "right arrow": "right",
            "page up": "pageup", "page down": "pagedown", "home": "home", "end": "end",
        ]
        guard let key = aliases[name] else { return nil }
        injector.key(key, modifiers: [])
        return "Pressed \(name)"
    }

    private func scrollRequest(in phrase: String) -> (String, Double)? {
        let directions = ["down": "down", "up": "up", "left": "left", "right": "right"]
        guard phrase.hasPrefix("scroll") || phrase.hasPrefix("page ") else { return nil }
        guard let direction = directions.first(where: { phrase.contains($0.key) })?.value
        else { return nil }

        var amount = 6.0
        if phrase.contains("a bit") || phrase.contains("a little") || phrase.contains("slightly") {
            amount = 2
        }
        if phrase.contains("a lot") || phrase.contains("way") || phrase.contains("all the way") {
            amount = 20
        }
        let words = ["one": 1.0, "two": 2, "three": 3, "four": 4, "five": 5,
                     "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10]
        for (word, value) in words where phrase.contains(word) { amount = value }
        if let digits = phrase.split(whereSeparator: { !$0.isNumber })
            .first.flatMap({ Double($0) }) { amount = digits }
        return (direction, min(amount, 40))
    }

    private func scroll(_ direction: String, amount: Double) {
        let step = 60.0
        var dx = 0.0, dy = 0.0
        switch direction {
        case "down": dy = -step
        case "up": dy = step
        case "left": dx = step
        case "right": dx = -step
        default: return
        }
        injector.scroll(dx: dx, dy: dy, phase: .begin)
        for _ in 0..<Int(amount) {
            injector.scroll(dx: dx, dy: dy, phase: .change)
        }
        injector.scroll(dx: 0, dy: 0, phase: .end)
    }

    /// Phrase → action. Keep adding here; everything is one line.
    private let simple: [String: (EventInjector) -> String] = [
        "click": { $0.click(button: .left); return "Click" },
        "tap": { $0.click(button: .left); return "Click" },
        "double click": { $0.click(button: .left, clicks: 2); return "Double click" },
        "right click": { $0.click(button: .right); return "Right click" },
        "middle click": { $0.click(button: .center); return "Middle click" },

        "copy": { $0.key("c", modifiers: ["command"]); return "Copy" },
        "paste": { $0.key("v", modifiers: ["command"]); return "Paste" },
        "cut": { $0.key("x", modifiers: ["command"]); return "Cut" },
        "select all": { $0.key("a", modifiers: ["command"]); return "Select all" },
        "undo": { $0.key("z", modifiers: ["command"]); return "Undo" },
        "redo": { $0.key("z", modifiers: ["command", "shift"]); return "Redo" },
        "save": { $0.key("s", modifiers: ["command"]); return "Save" },
        "print": { $0.key("p", modifiers: ["command"]); return "Print" },
        "bold": { $0.key("b", modifiers: ["command"]); return "Bold" },
        "italic": { $0.key("i", modifiers: ["command"]); return "Italic" },

        "new tab": { $0.key("t", modifiers: ["command"]); return "New tab" },
        "close tab": { $0.key("w", modifiers: ["command"]); return "Close tab" },
        "new window": { $0.key("n", modifiers: ["command"]); return "New window" },
        "close window": { $0.key("w", modifiers: ["command", "shift"]); return "Close window" },
        "next tab": { $0.key("right", modifiers: ["command", "option"]); return "Next tab" },
        "previous tab": { $0.key("left", modifiers: ["command", "option"]); return "Previous tab" },
        "reload": { $0.key("r", modifiers: ["command"]); return "Reload" },
        "go back": { $0.key("[", modifiers: ["command"]); return "Back" },
        "go forward": { $0.key("]", modifiers: ["command"]); return "Forward" },
        "switch app": { $0.key("tab", modifiers: ["command"]); return "Switch app" },
        "quit app": { $0.key("q", modifiers: ["command"]); return "Quit app" },
        "minimize": { $0.key("m", modifiers: ["command"]); return "Minimize" },
        "full screen": { $0.key("f", modifiers: ["command", "control"]); return "Full screen" },

        "zoom in": { $0.key("=", modifiers: ["command"]); return "Zoom in" },
        "zoom out": { $0.key("-", modifiers: ["command"]); return "Zoom out" },
        "actual size": { $0.key("0", modifiers: ["command"]); return "Actual size" },

        "mission control": { $0.gesture("missionControl") ?? "Mission Control" },
        "show desktop": { $0.gesture("showDesktop") ?? "Show Desktop" },
        "launchpad": { $0.gesture("launchpad") ?? "Launchpad" },
        "spotlight": { $0.gesture("spotlight") ?? "Spotlight" },
        "app expose": { $0.gesture("appExpose") ?? "App Exposé" },
        "next space": { $0.gesture("spaceRight") ?? "Space →" },
        "previous space": { $0.gesture("spaceLeft") ?? "Space ←" },

        "screenshot": { $0.key("4", modifiers: ["command", "shift"]); return "Screenshot" },
        "lock screen": { $0.key("q", modifiers: ["command", "control"]); return "Lock screen" },
        "volume up": {
            _ = $0
            Shell.run("/usr/bin/osascript",
                      ["-e", "set volume output volume ((output volume of (get volume settings)) + 10)"])
            return "Volume up"
        },
        "volume down": {
            _ = $0
            Shell.run("/usr/bin/osascript",
                      ["-e", "set volume output volume ((output volume of (get volume settings)) - 10)"])
            return "Volume down"
        },
        "mute": {
            _ = $0
            Shell.run("/usr/bin/osascript", ["-e", "set volume with output muted"])
            return "Muted"
        },
        "unmute": {
            _ = $0
            Shell.run("/usr/bin/osascript", ["-e", "set volume without output muted"])
            return "Unmuted"
        },
    ]
}
