import Foundation
public let demoEnv = ProcessInfo.processInfo.environment
extension GamepadState {
    public static func demo() -> GamepadState {
        var s = GamepadState()
        if demoEnv["JB_IDLE"] != nil { return s }
        let two = demoEnv["JB_OUT"] == "twoGamepads"
        let mouse = demoEnv["JB_PAGE"] == "Pointer"
        s.apply(JoyConInput(buttons: two ? (demoEnv["JB_Z"] != nil ? [.zl] : [.left, .leftSL]) : [.zl, .down], stick: SIMD2(-0.62, 0.45), batteryVolts: 4, mouse: MouseSample(x: 0, y: 0, distance: 3000), rotation: SIMD3(0, 0, 2)), from: .left)
        s.apply(JoyConInput(buttons: two ? (demoEnv["JB_Z"] != nil ? [.zr, .r] : [.y]) : mouse ? [] : [.a, .rightSR], stick: SIMD2(mouse ? 0 : 0, 0), batteryVolts: 4, mouse: MouseSample(x: 0, y: 0, distance: mouse ? 20 : 3000), rotation: SIMD3(0, 0, 118)), from: .right)
        return s
    }
}
extension GamepadState { public static func demo(at t: Double) -> GamepadState {
        var s = GamepadState(); let two = demoEnv["JB_OUT"] == "twoGamepads"
        let l: [Buttons] = two ? [.left, .down, .zl, .right, .leftSL, .l] : [.zl, .l, .up, .right, .down, .left]
        let r: [Buttons] = two ? [.a, .x, .zr, .y, .rightSL, .r] : [.a, .b, .y, .x, .zr, .r]
        let k = Int(t / 0.7), on = t.truncatingRemainder(dividingBy: 0.7) < 0.45, aim = demoEnv["JB_AIM"] != nil
        let a = Float(t * 2.2), m = Float(0.9)
        s.apply(JoyConInput(buttons: aim ? .zl : on && k % 2 == 0 ? l[(k / 2) % 6] : [], stick: aim ? .zero : SIMD2(cos(a) * m, sin(a) * m), batteryVolts: 4, mouse: MouseSample(x: 0, y: 0, distance: 3000), acceleration: SIMD3(0, 0, 1)), from: .left)
        s.apply(JoyConInput(buttons: aim ? [] : on && k % 2 == 1 ? r[(k / 2) % 6] : [], stick: aim ? .zero : SIMD2(sin(a * 0.7) * 0.8, 0), batteryVolts: 4, mouse: MouseSample(x: 0, y: 0, distance: 3000), acceleration: SIMD3(0, 0, 1), rotation: aim ? SIMD3(cos(a) * 22, 0, -sin(a) * 28) : .zero, counter: UInt32(t * 1000)), from: .right)
        return s } }
extension Battery { public static func demo(_ level: Int) -> Battery { Battery(level: level, volts: 3.65, source: .gauge) } }
extension JoyConColors { public static func demo(_ side: Side) -> JoyConColors? {
    guard demoEnv["JB_COLORS"] != nil else { return nil }
    var d = [UInt8](repeating: 0xFF, count: 64); let a: [UInt8] = side == .left ? [0xB7,0xA5,0xEA] : [0xA5,0xD9,0x8C]
    for i in 0..<3 { d[0x19+i] = 0x2D; d[0x1C+i] = 0xE0; d[0x1F+i] = a[i] }
    return JoyConColors(FlashBlock(raw: d)) } }
