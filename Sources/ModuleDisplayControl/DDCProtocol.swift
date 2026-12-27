import Foundation

public enum DDCVCP {
    public static let brightness: UInt8 = 0x10
    public static let contrast: UInt8 = 0x12
}

public struct DDCReading: Equatable {
    public let current: UInt16
    public let maximum: UInt16

    public init(current: UInt16, maximum: UInt16) {
        self.current = current
        self.maximum = maximum
    }

    public var percent: Double {
        guard maximum > 0 else { return 0 }
        return min(max(Double(current) / Double(maximum) * 100.0, 0), 100)
    }
}

/// DDC/CI packet framing and checksum helpers.
///
/// Apple Silicon `IOAVService` uses Apple's framing where the source address is passed
/// as the I2C data address, while Intel IOKit I2C expects standard DDC/CI packets that
/// include the 0x51 source byte. Both formats use the same VCP payload and reply layout.
public enum DDCWire {
    public static func checksum(seed: UInt8, bytes: ArraySlice<UInt8>) -> UInt8 {
        var value = seed
        for byte in bytes {
            value ^= byte
        }
        return value
    }

    // MARK: - Standard DDC/CI packets (Intel IOKit I2C)

    public static func standardWritePacket(command: UInt8, value: UInt16) -> [UInt8] {
        var packet: [UInt8] = [
            0x51,
            0x84,
            0x03,
            command,
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ]
        packet.append(checksum(seed: 0x6E, bytes: packet[0..<packet.count]))
        return packet
    }

    public static func standardReadPacket(command: UInt8) -> [UInt8] {
        var packet: [UInt8] = [0x51, 0x82, 0x01, command]
        packet.append(checksum(seed: 0x6E, bytes: packet[0..<packet.count]))
        return packet
    }

    // MARK: - Apple Silicon IOAVService packets

    public static func appleSiliconWritePacket(command: UInt8, value: UInt16) -> [UInt8] {
        let payload: [UInt8] = [
            command,
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ]
        var packet: [UInt8] = [UInt8(0x80 | (payload.count + 1)), UInt8(payload.count)] + payload + [0]
        let seed: UInt8 = (0x37 << 1) ^ 0x51
        packet[packet.count - 1] = checksum(seed: seed, bytes: packet[0..<(packet.count - 1)])
        return packet
    }

    public static func appleSiliconReadPacket(command: UInt8) -> [UInt8] {
        let payload: [UInt8] = [command]
        var packet: [UInt8] = [UInt8(0x80 | (payload.count + 1)), UInt8(payload.count)] + payload + [0]
        packet[packet.count - 1] = checksum(seed: 0x37 << 1, bytes: packet[0..<(packet.count - 1)])
        return packet
    }

    /// Parses an 11-byte DDC/CI Get VCP Feature reply.
    public static func parseReply(_ reply: [UInt8], command: UInt8) -> DDCReading? {
        guard reply.count >= 11 else { return nil }
        guard reply[0] == 0x6E, reply[1] == 0x88, reply[2] == 0x02, reply[3] == 0x00, reply[4] == command else {
            return nil
        }
        let expected = checksum(seed: 0x50, bytes: reply[0..<10])
        guard reply[10] == expected else { return nil }
        let maximum = UInt16(reply[6]) << 8 | UInt16(reply[7])
        let current = UInt16(reply[8]) << 8 | UInt16(reply[9])
        return DDCReading(current: current, maximum: maximum)
    }
}

public protocol DDCTransport: AnyObject {
    func readVCP(_ command: UInt8) -> DDCReading?
    func writeVCP(_ command: UInt8, value: UInt16) -> Bool
    func close()
}
