import CoreGraphics

/// Names the phone sends → US virtual key codes and modifier flags.
enum Keys {

    private static let codes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44,
        "n": 45, "m": 46, ".": 47, "`": 50,
        "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51,
        "escape": 53, "esc": 53, "forwarddelete": 117,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "home": 115, "end": 119, "pageup": 116, "pagedown": 121, "help": 114,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98,
        "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    ]

    private static let modifiers: [String: (code: CGKeyCode, flag: CGEventFlags)] = [
        "command": (55, .maskCommand), "cmd": (55, .maskCommand),
        "shift": (56, .maskShift),
        "option": (58, .maskAlternate), "alt": (58, .maskAlternate),
        "control": (59, .maskControl), "ctrl": (59, .maskControl),
        "capslock": (57, .maskAlphaShift),
    ]

    static func code(_ name: String) -> CGKeyCode? {
        let key = name.lowercased()
        return codes[key] ?? modifiers[key]?.code
    }

    static func modifierCode(_ name: String) -> CGKeyCode? {
        modifiers[name.lowercased()]?.code
    }

    static func flags(_ names: [String]) -> CGEventFlags {
        names.reduce(into: CGEventFlags()) { flags, name in
            let key = name.lowercased()
            if key == "fn" {
                flags.insert(.maskSecondaryFn)
            } else if let flag = modifiers[key]?.flag {
                flags.insert(flag)
            }
        }
    }
}
