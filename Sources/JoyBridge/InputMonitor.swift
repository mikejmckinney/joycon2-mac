import JoyConKit
import SwiftUI

/// What the Joy-Cons are doing, for the window, and only while it is open.
/// Kept apart from Bridge, so that a report doesn't redraw the menu.
final class InputMonitor: ObservableObject {
    /// The held buttons, named as in the key map.
    @Published private(set) var pressed: Set<String> = []
    @Published private(set) var tilted: Set<Side> = []
    @Published private(set) var surfaces: Set<Side> = []
    /// Changes with every report, so only the parts that move watch it.
    let motion = MotionMonitor()

    /// Starts empty, so a Joy-Con that left while the window was closed isn't shown.
    var isWatched = false {
        didSet { apply(GamepadState.demo()); if demoEnv["JB_ANIM"] != nil, isWatched { let t0 = Date(); RunLoop.main.add(Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in self?.apply(.demo(at: Date().timeIntervalSince(t0))) }, forMode: .common) } }
    }

    func show(_ state: GamepadState) {
        if isWatched { apply(state) }
    }

    private func apply(_ state: GamepadState) {
        motion.state = state
        // Publishing an unchanged value would redraw the window for nothing.
        let newPressed = state.pressed
        if newPressed != pressed { pressed = newPressed }
        let newSurfaces = state.surfaces(after: surfaces)
        if newSurfaces != surfaces { surfaces = newSurfaces }
        let newTilted = Set(Side.allCases.filter { side in
            state.reading(side).map { ($0.stick * $0.stick).sum() > 0.09 } ?? false
        })
        if newTilted != tilted { tilted = newTilted }
    }
}

final class MotionMonitor: ObservableObject {
    @Published fileprivate(set) var state = GamepadState()
}
