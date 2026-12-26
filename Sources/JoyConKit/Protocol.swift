import Foundation

// The Joy-Con 2 talks a Nintendo protocol over Bluetooth LE, not standard HID.
// Layouts here come from https://github.com/ndeadly/switch2_controller_research.

public enum GATT {
    public static let service = "ab7de9be-89fe-49ad-828f-118f09df7fd0"
    public static let input = "ab7de9be-89fe-49ad-828f-118f09df7fd2"
    public static let command = "649d4ac9-8eb7-4e6c-af44-1ea54fe5f005"
    public static let response = "c765a961-d9d8-4d36-a20a-5315b111836a"

    /// Input report 0x07 or 0x08. Only its battery level is used.
    public static func status(_ side: Side) -> String {
        switch side {
        case .left: "cc1bbbb5-7354-4d32-a716-a81cb241a32a"
        case .right: "d5a9e01e-2ffc-4cca-b20c-8b67142bf442"
        }
    }

    public static func rumble(_ side: Side) -> String {
        switch side {
        case .left: "289326cb-a471-485d-a8f4-240c14f18241"
        case .right: "fa19b0fb-cd1f-46a7-84a1-bbb09e00c149"
        }
    }
}

public enum Side: String, CaseIterable, Sendable {
    case left, right

    init?(productID: UInt16) {
        switch productID {
        case 0x2067: self = .left
        case 0x2066: self = .right
        default: return nil
        }
    }
}

public struct BluetoothAddress: Equatable, Sendable {
    /// Least significant byte first, the order the controller uses.
    public let bytes: [UInt8]

    init(bytes: [UInt8]) {
        precondition(bytes.count == 6)
        self.bytes = bytes
    }

    /// Accepts `aa-bb-cc-dd-ee-ff` and `AA:BB:CC:DD:EE:FF`.
    public init?(_ text: String) {
        let parts = text.split(whereSeparator: { $0 == "-" || $0 == ":" })
        let values = parts.compactMap { $0.count == 2 ? UInt8($0, radix: 16) : nil }
        guard parts.count == 6, values.count == 6 else { return nil }
        bytes = values.reversed()
    }

    /// The console registers a second address, one below its own.
    var alternate: BluetoothAddress {
        BluetoothAddress(bytes: [bytes[0] &- 1] + bytes[1...])
    }
}

public struct Advertisement: Equatable, Sendable {
    public let side: Side
    /// The host this Joy-Con is trying to reach, or nil when SYNC was held.
    public let bondedHost: BluetoothAddress?

    /// - Parameter manufacturerData: includes the two company ID bytes.
    public init?(manufacturerData: Data) {
        let data = [UInt8](manufacturerData)
        guard data.count >= 18,
              littleEndian(data[0...1]) == 0x0553,
              littleEndian(data[5...6]) == 0x057E,
              let side = Side(productID: UInt16(littleEndian(data[7...8])))
        else { return nil }
        self.side = side
        let host = [UInt8](data[12..<18])
        bondedHost = host.allSatisfy { $0 == 0 } ? nil : BluetoothAddress(bytes: host)
    }

    /// A Joy-Con calling for another host, such as the Switch 2 it belongs to,
    /// is left alone.
    public func isMeant(for mac: BluetoothAddress?) -> Bool {
        bondedHost == nil || bondedHost == mac
    }
}

public struct Command: Equatable, Sendable {
    let id: UInt8
    let subcommand: UInt8
    let payload: [UInt8]

    public var bytes: [UInt8] {
        [id, 0x91, 0x01, subcommand, 0x00, UInt8(payload.count), 0x00, 0x00] + payload
    }

    var isFlashRead: Bool { id == 0x02 && subcommand == 0x04 }

    static func readFlash(_ address: UInt32) -> Command {
        let little = (0..<4).map { UInt8(truncatingIfNeeded: address >> ($0 * 8)) }
        return Command(id: 0x02, subcommand: 0x04, payload: [FlashBlock.size, 0x7E, 0, 0] + little)
    }

    static func setFeatureMask(_ mask: UInt8) -> Command {
        Command(id: 0x0C, subcommand: 0x02, payload: [mask, 0, 0, 0])
    }

    static func enableFeatures(_ mask: UInt8) -> Command {
        Command(id: 0x0C, subcommand: 0x04, payload: [mask, 0, 0, 0])
    }

    /// SDL and JoyCon2Mac send these bytes before using vibration. What they
    /// set isn't known.
    static let prepareVibration = Command(
        id: 0x0A, subcommand: 0x08,
        payload: [0x01] + [UInt8](repeating: 0xFF, count: 8) + [0x35, 0x00, 0x46] + [UInt8](repeating: 0, count: 8)
    )

    static func setPlayerLEDs(_ pattern: UInt8) -> Command {
        Command(id: 0x09, subcommand: 0x07, payload: [pattern, 0, 0, 0, 0, 0, 0, 0])
    }

    /// Sample 3 is the double click the console plays when a Joy-Con connects.
    static let playConnectSample = Command(id: 0x0A, subcommand: 0x02, payload: [3, 0, 0, 0])

    static func exchangeAddresses(_ host: BluetoothAddress) -> Command {
        Command(id: 0x15, subcommand: 0x01, payload: [0, 2] + host.bytes + host.alternate.bytes)
    }

    static func exchangeKeys(_ key: [UInt8]) -> Command {
        Command(id: 0x15, subcommand: 0x04, payload: [0] + key)
    }

    static func challenge(_ challenge: [UInt8]) -> Command {
        Command(id: 0x15, subcommand: 0x02, payload: [0] + challenge)
    }

    static let finishPairing = Command(id: 0x15, subcommand: 0x03, payload: [0])

    static func sendPairingInfo(_ host: BluetoothAddress, key: [UInt8]) -> Command {
        Command(id: 0x03, subcommand: 0x07, payload: host.bytes + key)
    }

    static let storePairingInfo = Command(id: 0x03, subcommand: 0x09, payload: [])
}

struct Response: Equatable {
    let id: UInt8
    let subcommand: UInt8
    let payload: [UInt8]

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 8, bytes[1] == 0x01 else { return nil }
        id = bytes[0]
        subcommand = bytes[3]
        payload = [UInt8](bytes[8...])
    }

    func answers(_ command: Command) -> Bool {
        guard id == command.id, subcommand == command.subcommand else { return false }
        // Flash reads look alike, so a late reply must also match the address.
        guard command.isFlashRead else { return true }
        return payload.count >= 8 && payload[4...7] == command.payload[4...7]
    }

    /// The controller's half of the pairing key.
    var pairingKey: [UInt8]? {
        payload.count == 17 ? [UInt8](payload[1...]) : nil
    }
}

struct FlashBlock {
    static let size: UInt8 = 0x40
    let data: [UInt8]
    init(raw: [UInt8]) { data = raw }

    init?(_ response: Response) {
        guard response.payload.count == 8 + Int(Self.size) else { return nil }
        data = [UInt8](response.payload[8...])
    }
}

func littleEndian(_ bytes: ArraySlice<UInt8>) -> UInt32 {
    bytes.reversed().reduce(0) { $0 << 8 | UInt32($1) }
}
