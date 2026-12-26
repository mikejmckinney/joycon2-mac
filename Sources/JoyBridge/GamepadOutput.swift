import CoreHID
import Foundation
import JoyConKit
import Security

struct GamepadNotAllowed: LocalizedError {
    let errorDescription: String? = "macOS refused to create a virtual gamepad for this build."
}

/// Presents the Joy-Cons to every app as one gamepad. macOS only allows this
/// for apps signed with an entitlement that Apple grants per developer.
final class GamepadOutput: Output {
    private static let entitlement = "com.apple.developer.hid.virtual.device"

    private let device: HIDVirtualDevice
    private let requests: RequestHandler
    private let reports: AsyncStream<Data>.Continuation
    private var nextMove: Timer?
    /// Which gamepad button each Joy-Con button presses.
    var map: GamepadMap
    /// Aims with the right stick when set.
    var gyro: GyroStick?
    /// Measures the game when set, instead of passing input on.
    var match: GyroMatch?
    var onMatch: (GyroMatch.Progress) -> Void = { _ in }

    /// Whether this build carries the entitlement.
    static let isEntitled: Bool = {
        if demoEnv["JB_OUT"] != nil { return true }
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, entitlement as CFString, nil) as? Bool ?? false
    }()

    /// - Parameters:
    ///   - name: what games call it.
    ///   - gyro: aims with the right stick when set.
    ///   - onRumble: called on the main queue when a game wants the controller
    ///     to shake.
    init(
        name: String = "Joy-Con 2 (JoyBridge)", map: GamepadMap, gyro: GyroStick?,
        onRumble: @escaping (Rumble, TimeInterval) -> Void
    ) throws {
        let properties = HIDVirtualDevice.Properties(
            descriptor: XboxReport.descriptor,
            vendorID: XboxReport.vendorID,
            productID: XboxReport.productID,
            transport: .bluetoothLowEnergy,
            product: name,
            serialNumber: name
        )
        guard let device = HIDVirtualDevice(properties: properties) else { throw GamepadNotAllowed() }
        self.device = device
        self.map = map
        self.gyro = gyro
        requests = RequestHandler(onRumble: onRumble)

        let (stream, continuation) = AsyncStream<Data>.makeStream()
        reports = continuation
        Task { [requests] in
            await device.activate(delegate: requests)
            for await report in stream {
                do {
                    try await device.dispatchInputReport(data: report, timestamp: .now)
                } catch {
                    Log.write("gamepad report failed: \(error.localizedDescription)")
                }
            }
        }
    }

    func update(_ state: GamepadState) {
        nextMove?.invalidate()
        nextMove = nil
        let now = ProcessInfo.processInfo.systemUptime
        if let (seen, rightStick, progress) = match?.update(state, now: now) {
            reports.yield(XboxReport.encode(seen, map: map, rightStick: rightStick))
            if progress != .running, progress != .step { match = nil }
            return onMatch(progress)
        }
        let rightStick = gyro?.rightStick(state, now: now)
        reports.yield(XboxReport.encode(state, map: map, rightStick: rightStick))
        guard let end = gyro?.movesUntil else { return }
        // The next report normally gets here first and cancels this.
        let timer = Timer(timeInterval: max(0, end - now), repeats: false) { [weak self] _ in self?.update(state) }
        RunLoop.main.add(timer, forMode: .common)
        nextMove = timer
    }

    func stop() {
        match = nil
        update(GamepadState())
        reports.finish()
    }
}

/// Two gamepads, one for each Joy-Con held sideways, so two people can play.
final class TwoPlayerOutput: Output {
    /// Who holds what. The rumble that games send needs it too.
    private final class Players {
        var sides: [Side]

        init(_ sides: [Side]) { self.sides = sides }
    }

    private let players: Players
    /// Player 1's comes first, because games tend to number players in that order.
    private let gamepads: [GamepadOutput]

    var map: GamepadMap {
        didSet { gamepads.forEach { $0.map = map } }
    }

    /// Player 1's Joy-Con first. The gamepads stay when this changes, so a game
    /// keeps both players.
    var sides: [Side] {
        get { players.sides }
        set { players.sides = newValue }
    }

    init(map: GamepadMap, sides: [Side], onRumble: @escaping (Side, Rumble, TimeInterval) -> Void) throws {
        let players = Players(sides)
        func gamepad(_ index: Int) throws -> GamepadOutput {
            try GamepadOutput(name: "Joy-Con 2 Player \(index + 1) (JoyBridge)", map: map, gyro: nil) {
                onRumble(players.sides[index], $0, $1)
            }
        }
        let first = try gamepad(0)
        do {
            gamepads = [first, try gamepad(1)]
        } catch {
            first.stop()
            throw error
        }
        self.players = players
        self.map = map
    }

    func update(_ state: GamepadState) {
        for (gamepad, side) in zip(gamepads, players.sides) { gamepad.update(state.sideways(side)) }
    }

    func stop() {
        gamepads.forEach { $0.stop() }
    }
}

/// Receives what games send to the gamepad. Rumble is all it understands.
/// Unchecked, because `onRumble` never changes and only runs on the main queue.
private final class RequestHandler: HIDVirtualDeviceDelegate, @unchecked Sendable {
    private let onRumble: (Rumble, TimeInterval) -> Void

    init(onRumble: @escaping (Rumble, TimeInterval) -> Void) {
        self.onRumble = onRumble
    }

    func hidVirtualDevice(
        _ device: HIDVirtualDevice, receivedSetReportRequestOfType type: HIDReportType, id: HIDReportID?, data: Data
    ) throws {
        // Apple doesn't document whether the data starts with the report ID.
        let report = data.count == 8 ? Data([3]) + data : data
        guard type == .output, let (rumble, duration) = XboxReport.decodeRumble(report) else { return }
        DispatchQueue.main.async { [onRumble] in onRumble(rumble, duration) }
    }

    func hidVirtualDevice(
        _ device: HIDVirtualDevice, receivedGetReportRequestOfType type: HIDReportType, id: HIDReportID?, maxSize: size_t
    ) throws -> Data {
        Data()
    }
}
