import ApplicationServices
import CoreGraphics
import Foundation

/// Posts synthetic pointer, scroll and keyboard events into the window server,
/// shaped to feel like the built-in Multi-Touch trackpad.
final class EventInjector {

    struct Config {
        /// Multiplies raw finger travel. 1.0 ≈ the middle notch of
        /// System Settings › Trackpad › Tracking speed.
        var sensitivity: Double = 1.0
        /// 0 = linear (every finger millimetre is the same), 1 = macOS-like curve.
        var acceleration: Double = 1.0
        var scrollSpeed: Double = 1.0
        /// Content follows the fingers, as on a stock trackpad.
        var naturalScrolling: Bool = true
    }

    enum Phase: String {
        case begin, change, end, momentum, momentumEnd
    }

    // Scroll/momentum phase fields are not exposed as named CGEventField cases.
    private static let scrollPhaseField = CGEventField(rawValue: 99)!
    private static let momentumPhaseField = CGEventField(rawValue: 123)!
    private static let continuousField = CGEventField(rawValue: 88)!

    private let queue = DispatchQueue(label: "macpad.events", qos: .userInteractive)
    private let source: CGEventSource?

    private var config = Config()
    private var heldFlags: CGEventFlags = []
    private var heldModifierKeys: Set<CGKeyCode> = []
    private var pressedButton: CGMouseButton?
    private var lastMoveAt = CFAbsoluteTimeGetCurrent()
    private var deltaRemX = 0.0, deltaRemY = 0.0
    private var scrollRemX = 0.0, scrollRemY = 0.0
    private var lastClickAt: CFAbsoluteTime = 0
    private var lastClickCount = 0

    init() {
        source = CGEventSource(stateID: .hidSystemState)
        // Don't freeze the user's own trackpad/mouse after we inject something.
        source?.localEventsSuppressionInterval = 0
    }

    // MARK: - Permission

    /// True once this process is allowed to post events. Passing `prompt`
    /// raises the system "allow Accessibility" dialog the first time.
    static func isTrusted(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue()
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    // MARK: - Config

    func update(_ mutate: @escaping (inout Config) -> Void) {
        queue.async { mutate(&self.config) }
    }

    // MARK: - Pointer

    func move(dx: Double, dy: Double) {
        queue.async {
            let now = CFAbsoluteTimeGetCurrent()
            let gap = now - self.lastMoveAt
            let dt = min(max(gap, 0.004), 0.05)
            self.lastMoveAt = now

            let travel = (dx * dx + dy * dy).squareRoot()
            // A new stroke starts slow. Without this the first packet after a
            // pause carries a whole gesture's travel and the pointer jumps.
            let gain = gap > 0.12 ? self.pointerGain(forSpeed: 0)
                                  : self.pointerGain(forSpeed: travel / dt)
            guard let from = CGEvent(source: nil)?.location else { return }

            let wanted = CGPoint(x: from.x + dx * gain, y: from.y + dy * gain)
            let to = Self.clampToDisplays(wanted, comingFrom: from)
            self.postPointer(at: to, movedBy: CGVector(dx: to.x - from.x, dy: to.y - from.y))
        }
    }

    /// Absolute placement, used by the "move cursor here" overlay.
    func warp(toFraction fx: Double, _ fy: Double) {
        queue.async {
            let bounds = CGDisplayBounds(CGMainDisplayID())
            let to = CGPoint(x: bounds.minX + bounds.width * fx,
                             y: bounds.minY + bounds.height * fy)
            self.postPointer(at: to, movedBy: .zero)
        }
    }

    private func postPointer(at point: CGPoint, movedBy delta: CGVector) {
        let type: CGEventType
        switch pressedButton {
        case .left: type = .leftMouseDragged
        case .right: type = .rightMouseDragged
        case .center: type = .otherMouseDragged
        default: type = .mouseMoved
        }

        // The integer delta fields are what games and canvas apps read, so
        // carry the fractional part over instead of throwing it away.
        let dx = delta.dx + deltaRemX
        let dy = delta.dy + deltaRemY
        let idx = dx.rounded(.towardZero)
        let idy = dy.rounded(.towardZero)
        deltaRemX = dx - idx
        deltaRemY = dy - idy

        guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: point,
                                  mouseButton: pressedButton ?? .left) else { return }
        event.flags = heldFlags
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(idx))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(idy))
        event.post(tap: .cghidEventTap)
    }

    /// macOS-ish pointer acceleration: slow fingers are precise, fast fingers fly.
    private func pointerGain(forSpeed speed: Double) -> Double {
        let minGain = 0.55, maxGain = 2.7, topSpeed = 1600.0
        let t = min(1, max(0, speed / topSpeed))
        let curved = minGain + (maxGain - minGain) * pow(t, 0.72)
        let gain = minGain + (curved - minGain) * config.acceleration
        return gain * config.sensitivity
    }

    private static func clampToDisplays(_ point: CGPoint, comingFrom origin: CGPoint) -> CGPoint {
        let screens = activeDisplayBounds()
        if screens.contains(where: { $0.contains(point) }) { return point }
        // Stay on whichever display the pointer is leaving, like a real cursor.
        let home = screens.first(where: { $0.contains(origin) }) ?? screens.first
        guard let rect = home else { return point }
        return CGPoint(x: min(max(point.x, rect.minX), rect.maxX - 1),
                       y: min(max(point.y, rect.minY), rect.maxY - 1))
    }

    private static func activeDisplayBounds() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return [CGDisplayBounds(CGMainDisplayID())]
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else {
            return [CGDisplayBounds(CGMainDisplayID())]
        }
        return ids.prefix(Int(count)).map(CGDisplayBounds)
    }

    // MARK: - Buttons

    func click(button: CGMouseButton, clicks: Int = 1) {
        queue.async {
            guard let point = CGEvent(source: nil)?.location else { return }
            // Chain taps into double/triple clicks the way a trackpad does.
            let now = CFAbsoluteTimeGetCurrent()
            var state = clicks
            if clicks == 1, button == .left, now - self.lastClickAt < 0.35 {
                state = min(self.lastClickCount + 1, 3)
            }
            self.lastClickAt = now
            self.lastClickCount = state

            let (down, up) = Self.mouseTypes(for: button)
            for i in (state - clicks + 1)...state {
                self.postButton(down, button: button, at: point, clickState: i)
                self.postButton(up, button: button, at: point, clickState: i)
            }
        }
    }

    func press(button: CGMouseButton) {
        queue.async {
            guard self.pressedButton == nil, let point = CGEvent(source: nil)?.location else { return }
            self.pressedButton = button
            self.postButton(Self.mouseTypes(for: button).down, button: button, at: point, clickState: 1)
        }
    }

    func release() {
        queue.async {
            guard let button = self.pressedButton,
                  let point = CGEvent(source: nil)?.location else { return }
            self.pressedButton = nil
            self.postButton(Self.mouseTypes(for: button).up, button: button, at: point, clickState: 1)
        }
    }

    private func postButton(_ type: CGEventType, button: CGMouseButton,
                            at point: CGPoint, clickState: Int) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: point, mouseButton: button) else { return }
        event.flags = heldFlags
        event.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
        event.post(tap: .cghidEventTap)
    }

    private static func mouseTypes(for button: CGMouseButton) -> (down: CGEventType, up: CGEventType) {
        switch button {
        case .right: return (.rightMouseDown, .rightMouseUp)
        case .center: return (.otherMouseDown, .otherMouseUp)
        default: return (.leftMouseDown, .leftMouseUp)
        }
    }

    // MARK: - Scrolling

    /// `dx`/`dy` are finger travel in points, screen-space (y grows downward).
    func scroll(dx: Double, dy: Double, phase: Phase) {
        queue.async {
            let factor = 1.6 * self.config.scrollSpeed
            let sign: Double = self.config.naturalScrolling ? 1 : -1
            let wantY = dy * factor * sign + self.scrollRemY
            let wantX = dx * factor * sign + self.scrollRemX
            let y = wantY.rounded(.towardZero)
            let x = wantX.rounded(.towardZero)
            self.scrollRemY = wantY - y
            self.scrollRemX = wantX - x

            // A phase-only event (begin/end) must still be delivered.
            if x == 0, y == 0, phase == .change { return }
            if phase == .begin || phase == .end {
                self.scrollRemX = 0
                self.scrollRemY = 0
            }
            self.postScroll(x: Int32(x), y: Int32(y), phase: phase, extraFlags: [])
        }
    }

    /// Pinch. macOS has no public API for a real magnify gesture, so this sends
    /// ⌘-scroll, which every app that zooms understands.
    func zoom(by amount: Double) {
        queue.async {
            let ticks = (amount * 40).rounded(.towardZero)
            guard ticks != 0 else { return }
            self.postScroll(x: 0, y: Int32(ticks), phase: .change, extraFlags: .maskCommand)
        }
    }

    private func postScroll(x: Int32, y: Int32, phase: Phase, extraFlags: CGEventFlags) {
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel,
                                  wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0) else { return }
        event.flags = heldFlags.union(extraFlags)
        event.setIntegerValueField(Self.continuousField, value: 1)
        switch phase {
        // CoreGraphics phase values, which are not AppKit's NSEvent.Phase bitmask:
        // 1 began, 2 changed, 4 ended. Anything else is dropped by the window server.
        case .begin:
            event.setIntegerValueField(Self.scrollPhaseField, value: 1)
        case .change:
            event.setIntegerValueField(Self.scrollPhaseField, value: 2)
        case .end:
            event.setIntegerValueField(Self.scrollPhaseField, value: 4)
        case .momentum:
            event.setIntegerValueField(Self.momentumPhaseField, value: 2) // continue
        case .momentumEnd:
            event.setIntegerValueField(Self.momentumPhaseField, value: 3) // end
        }
        event.post(tap: .cghidEventTap)
    }

    // MARK: - Keyboard

    func type(text: String) {
        queue.async {
            for (index, line) in text.components(separatedBy: "\n").enumerated() {
                if index > 0 { self.postKey(Keys.code("return")!, flags: self.heldFlags) }
                // keyboardSetUnicodeString is only reliable for short runs.
                var units = Array(line.utf16)
                while !units.isEmpty {
                    let chunk = Array(units.prefix(16))
                    units.removeFirst(chunk.count)
                    self.postUnicode(chunk)
                }
            }
        }
    }

    /// Holds up the event stream, for shortcuts that need the UI to catch up
    /// (Spotlight has to take focus before anything can be typed into it).
    func pause(_ seconds: Double) {
        queue.async { Thread.sleep(forTimeInterval: seconds) }
    }

    func key(_ name: String, modifiers: [String]) {
        queue.async {
            guard let code = Keys.code(name) else { return }
            self.postKey(code, flags: self.heldFlags.union(Keys.flags(modifiers)))
        }
    }

    /// Sticky modifiers: the on-screen ⌘ ⌥ ⌃ ⇧ keys stay down until tapped again,
    /// so ⌘-drag, ⌘-tab-and-hold and ⇧-click all behave.
    func setHeldModifiers(_ names: [String]) {
        queue.async {
            let wanted = Set(names.compactMap { Keys.modifierCode($0) })
            for code in self.heldModifierKeys.subtracting(wanted) {
                self.postRawKey(code, down: false, flags: [])
            }
            self.heldFlags = Keys.flags(names)
            for code in wanted.subtracting(self.heldModifierKeys) {
                self.postRawKey(code, down: true, flags: self.heldFlags)
            }
            self.heldModifierKeys = wanted
        }
    }

    private func postKey(_ code: CGKeyCode, flags: CGEventFlags) {
        postRawKey(code, down: true, flags: flags)
        postRawKey(code, down: false, flags: flags)
    }

    private func postRawKey(_ code: CGKeyCode, down: Bool, flags: CGEventFlags) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
        else { return }
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }

    private func postUnicode(_ units: [UniChar]) {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
            else { continue }
            // Typed text carries no modifiers: inheriting a stray ⌘ from the
            // source state would turn "hi" into ⌘H ⌘I.
            event.flags = []
            var units = units
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            event.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Multi-finger gestures

    /// Three- and four-finger swipes have no public synthesis API either, so they
    /// run through the keyboard shortcuts that drive the same features.
    func gesture(_ name: String) -> String? {
        switch name {
        case "missionControl": key("up", modifiers: ["control"]); return "Mission Control"
        case "appExpose":      key("down", modifiers: ["control"]); return "App Exposé"
        case "spaceLeft":     key("left", modifiers: ["control"]); return "Space ←"
        case "spaceRight":    key("right", modifiers: ["control"]); return "Space →"
        case "showDesktop":   key("f11", modifiers: ["fn"]); return "Show Desktop"
        case "spotlight":     key("space", modifiers: ["command"]); return "Spotlight"
        case "launchpad":
            Shell.run("/usr/bin/open", ["-a", "Launchpad"])
            return "Launchpad"
        default: return nil
        }
    }
}

enum Shell {
    @discardableResult
    static func run(_ path: String, _ arguments: [String]) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = arguments
        do { try task.run() } catch { return false }
        return true
    }
}
