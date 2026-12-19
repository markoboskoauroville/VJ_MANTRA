// Mouse.swift: the on-screen knobs played with the mouse like an audio plugin (Marko, 19.12.2026 18:50, VJ3). Drag up / down
// turns (Shift = fine), the scroll wheel over a knob turns it, a click = PUSH, a double click = back to the preset's own value;
// knob 16 by scroll or drag = next / previous visualization. Every move goes the SAME path as the hardware
// (E16Link.inject -> VJ.turn): one state, so the device's ring and OLED follow at once (relative encoders: no jump when the
// hand goes back to the hardware), and everything works with no E16 plugged in.
import AppKit

final class KnobMouse: ObservableObject {
    static let shared = KnobMouse()
    /// the knob under the mouse (0-15), set by KnobCell's hover: highlighted on screen and brighter on the device (Marko 19:35:
    /// "hover over so I know which button is activated"); the wheel moves it with no click
    @Published var hovered: Int? { didSet { if hovered != oldValue { E16Link.shared.refresh(now: true) } } }
    private var monitor: Any?
    private var acc: CGFloat = 0
    private var accKnob: Int?

    /// pixels of drag per E16 click: a parameter knob 4 (Shift 16), knob 16 (a whole visualization a step) 28
    static func pxPerStep(knob: Int, fine: Bool) -> CGFloat { knob == 15 ? 28 : (fine ? 16 : 4) }

    private var keys: Any?
    func start() {
        // Cmd+F opens the search even while the stage (the web view) holds the keyboard; Escape closes it
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let cmd = e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
            if cmd, e.charactersIgnoringModifiers?.lowercased() == "f" { UIState.shared.open(); return nil }
            if e.keyCode == 53, UIState.shared.search { UIState.shared.close(); return nil }
            return e
        }
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            guard let self, let k = self.hovered else { return e }
            self.scroll(e, knob: k)
            return nil                                            // the wheel over a knob is the knob's, not the page's
        }
    }

    private func scroll(_ e: NSEvent, knob: Int) {
        if accKnob != knob { acc = 0; accKnob = knob }
        let fine = e.modifierFlags.contains(.shift)
        // Shift + wheel arrives as a sideways scroll on macOS: take whichever axis moved
        var d = abs(e.scrollingDeltaY) >= abs(e.scrollingDeltaX) ? e.scrollingDeltaY : -e.scrollingDeltaX
        if e.isDirectionInvertedFromDevice { d = -d }
        if !e.hasPreciseScrollingDeltas {                         // a mouse wheel: one notch = one click (knob 16: one visualization)
            let n = d > 0 ? 1 : (d < 0 ? -1 : 0)
            if n != 0 { KnobMouse.turn(knob, n * (fine || knob == 15 ? 1 : 2)) }
            return
        }
        acc += d                                                  // a trackpad: points, gathered like a drag
        let px = KnobMouse.pxPerStep(knob: knob, fine: fine) / (knob == 15 ? 1 : 2)
        let steps = Int(acc / px)
        if steps != 0 { acc -= CGFloat(steps) * px; KnobMouse.turn(knob, steps) }
    }

    /// the hardware's own message: CC (knob 1-16), relative (1..8 right, 128-n left)
    static func turn(_ knob: Int, _ steps: Int) {
        var left = steps
        while left != 0 {
            let s = max(-8, min(8, left)); left -= s
            E16Link.shared.inject([0xB0, UInt8(knob + 1), UInt8(s > 0 ? s : 128 + s)])
        }
    }
    static func push(_ knob: Int) { E16Link.shared.inject([0x90, UInt8(knob), 127]) }
    /// double click: back to the preset's own value (knob 16: nothing)
    static func reset(_ knob: Int) {
        let vj = VJ.shared
        guard knob < 15, let p = vj.current?.knobs[knob] else { return }
        vj.reset(p, source: "screen")
    }
}
