import CoreGraphics
import Foundation

/// Decodes the phone's JSON messages and drives the injector.
///
/// Wire format (one JSON object per frame, `t` is the type):
///   {"t":"move","dx":1.5,"dy":-2}
///   {"t":"scroll","dx":0,"dy":12,"p":"begin|change|end|momentum|momentumEnd"}
///   {"t":"zoom","d":0.04}
///   {"t":"click","b":"left|right|middle","n":1}
///   {"t":"down","b":"left"} / {"t":"up"}
///   {"t":"gesture","g":"missionControl"}
///   {"t":"text","s":"hello"} / {"t":"key","k":"return","mods":["command"]}
///   {"t":"mods","keys":["command","shift"]}
///   {"t":"voice","s":"scroll down a bit"}
///   {"t":"config","sensitivity":1.2,"natural":true,...}
final class CommandRouter {

    private let injector: EventInjector
    private lazy var voice = VoiceCommands(injector: injector)

    init(injector: EventInjector) {
        self.injector = injector
    }

    func handle(_ text: String, reply: @escaping (String) -> Void) {
        guard let data = text.data(using: .utf8),
              let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = message["t"] as? String else { return }

        let double: (String) -> Double = { (message[$0] as? NSNumber)?.doubleValue ?? 0 }

        switch type {
        case "move":
            injector.move(dx: double("dx"), dy: double("dy"))

        case "warp":
            injector.warp(toFraction: double("x"), double("y"))

        case "scroll":
            let phase = EventInjector.Phase(rawValue: message["p"] as? String ?? "change") ?? .change
            injector.scroll(dx: double("dx"), dy: double("dy"), phase: phase)

        case "zoom":
            injector.zoom(by: double("d"))

        case "click":
            injector.click(button: Self.button(message["b"] as? String),
                           clicks: (message["n"] as? Int) ?? 1)

        case "down":
            injector.press(button: Self.button(message["b"] as? String))

        case "up":
            injector.release()

        case "gesture":
            if let name = message["g"] as? String, let label = injector.gesture(name) {
                reply(Self.json(["t": "did", "label": label]))
            }

        case "text":
            if let string = message["s"] as? String { injector.type(text: string) }

        case "key":
            if let key = message["k"] as? String {
                injector.key(key, modifiers: message["mods"] as? [String] ?? [])
            }

        case "mods":
            injector.setHeldModifiers(message["keys"] as? [String] ?? [])

        case "voice":
            let spoken = message["s"] as? String ?? ""
            let label = voice.perform(spoken) ?? "Didn't catch “\(spoken)”"
            reply(Self.json(["t": "did", "label": label]))

        case "config":
            injector.update { config in
                if let value = message["sensitivity"] as? NSNumber {
                    config.sensitivity = value.doubleValue
                }
                if let value = message["acceleration"] as? NSNumber {
                    config.acceleration = value.doubleValue
                }
                if let value = message["scrollSpeed"] as? NSNumber {
                    config.scrollSpeed = value.doubleValue
                }
                if let value = message["natural"] as? Bool {
                    config.naturalScrolling = value
                }
            }

        case "hello":
            reply(Self.json([
                "t": "hello",
                "trusted": EventInjector.isTrusted(prompt: false),
                "host": Host.current().localizedName ?? "this Mac",
            ]))

        case "ping":
            reply(Self.json(["t": "pong"]))

        default:
            break
        }
    }

    private static func button(_ name: String?) -> CGMouseButton {
        switch name {
        case "right": return .right
        case "middle": return .center
        default: return .left
        }
    }

    static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}
