import Foundation

public enum DDCVCP {
    public static let brightness: UInt8 = 0x10
    public static let contrast: UInt8 = 0x12
    public static let powerMode: UInt8 = 0xD6
    public static let inputSource: UInt8 = 0x60

    // Convenience aliases used by callers/tests.
    public static let power: UInt8 = 0xD6
    public static let input: UInt8 = 0x60

    /// Order used when probing external displays. Kept sequential to avoid flooding
    /// cheap monitor DDC/CI controllers with back-to-back I2C requests.
    public static let probeOrder: [UInt8] = [brightness, contrast, powerMode, inputSource]

    public static func displayName(for command: UInt8) -> String {
        switch command {
        case brightness: return "亮度"
        case contrast: return "对比度"
        case powerMode: return "电源模式"
        case inputSource: return "输入源"
        default: return String(format: "VCP 0x%02X", command)
        }
    }
}

/// DDC VCP 0xD6 power mode values.
public enum DDCPowerMode: UInt16, Equatable, CaseIterable {
    case on = 0x01
    case standby = 0x04
    case off = 0x05

    public var displayName: String {
        switch self {
        case .on: return "开启"
        case .standby: return "待机"
        case .off: return "断电"
        }
    }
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

/// Three-state DDC capability result:
/// - `supported`: I2C succeeded and the monitor returned a valid success reply (reply[3] == 0x00).
/// - `unsupported`: I2C succeeded and the reply was valid, but the monitor rejected the VCP
///   (reply[3] != 0x00, e.g. 0x01 Unsupported VCP).
/// - `blocked`: transport/channel unavailable, write/read failed, timeout, or the reply was
///   corrupt/all-zero. This never claims the monitor does not support the feature.
public enum DDCFeatureSupportState: String, Equatable, Hashable {
    case supported
    case unsupported
    case blocked
}

/// Result of probing a single VCP feature on one display.
public struct DDCFeatureProbeResult: Equatable {
    public let vcpCode: UInt8
    public let name: String
    public let state: DDCFeatureSupportState
    public let reading: DDCReading?
    /// Human readable detail, especially for `unsupported` and `blocked` states.
    public let detail: String?
    public let probedAt: Date

    public init(
        vcpCode: UInt8,
        name: String,
        state: DDCFeatureSupportState,
        reading: DDCReading? = nil,
        detail: String? = nil,
        probedAt: Date = Date()
    ) {
        self.vcpCode = vcpCode
        self.name = name
        self.state = state
        self.reading = reading
        self.detail = detail
        self.probedAt = probedAt
    }

    /// Alias for `detail` when the state is `blocked`.
    public var errorMessage: String? {
        state == .blocked ? detail : nil
    }

    public static func supported(
        vcpCode: UInt8,
        name: String? = nil,
        reading: DDCReading,
        detail: String? = nil,
        probedAt: Date = Date()
    ) -> DDCFeatureProbeResult {
        DDCFeatureProbeResult(
            vcpCode: vcpCode,
            name: name ?? DDCVCP.displayName(for: vcpCode),
            state: .supported,
            reading: reading,
            detail: detail,
            probedAt: probedAt
        )
    }

    public static func unsupported(
        vcpCode: UInt8,
        name: String? = nil,
        detail: String? = nil,
        probedAt: Date = Date()
    ) -> DDCFeatureProbeResult {
        DDCFeatureProbeResult(
            vcpCode: vcpCode,
            name: name ?? DDCVCP.displayName(for: vcpCode),
            state: .unsupported,
            reading: nil,
            detail: detail ?? "显示器返回不支持该 VCP 功能",
            probedAt: probedAt
        )
    }

    public static func blocked(
        vcpCode: UInt8,
        name: String? = nil,
        detail: String,
        probedAt: Date = Date()
    ) -> DDCFeatureProbeResult {
        DDCFeatureProbeResult(
            vcpCode: vcpCode,
            name: name ?? DDCVCP.displayName(for: vcpCode),
            state: .blocked,
            reading: nil,
            detail: detail,
            probedAt: probedAt
        )
    }
}

/// Display-level DDC diagnostics aggregating the probed VCP capabilities.
public struct DisplayDDCDiagnostics: Equatable {
    public let stableID: String
    public let displayName: String
    public let isBuiltin: Bool
    public let results: [DDCFeatureProbeResult]
    public let probedAt: Date

    public init(
        stableID: String = "",
        displayName: String = "",
        isBuiltin: Bool = false,
        results: [DDCFeatureProbeResult] = [],
        probedAt: Date = Date()
    ) {
        self.stableID = stableID
        self.displayName = displayName
        self.isBuiltin = isBuiltin
        self.results = results
        self.probedAt = probedAt
    }

    public init(
        descriptor: DisplayDescriptor,
        results: [DDCFeatureProbeResult],
        probedAt: Date = Date()
    ) {
        self.init(
            stableID: descriptor.stableID,
            displayName: descriptor.name,
            isBuiltin: descriptor.isBuiltin,
            results: results,
            probedAt: probedAt
        )
    }

    public func result(for vcpCode: UInt8) -> DDCFeatureProbeResult? {
        results.first { $0.vcpCode == vcpCode }
    }

    public func state(for vcpCode: UInt8) -> DDCFeatureSupportState {
        result(for: vcpCode)?.state ?? .blocked
    }

    public var brightnessState: DDCFeatureSupportState { state(for: DDCVCP.brightness) }
    public var contrastState: DDCFeatureSupportState { state(for: DDCVCP.contrast) }
    public var powerModeState: DDCFeatureSupportState { state(for: DDCVCP.powerMode) }
    public var inputSourceState: DDCFeatureSupportState { state(for: DDCVCP.inputSource) }

    /// Overall DDC status: any supported feature makes DDC usable; otherwise any blocked
    /// feature means the channel is not reliably usable; otherwise all unsupported.
    public var overallState: DDCFeatureSupportState {
        if results.contains(where: { $0.state == .supported }) { return .supported }
        if results.isEmpty || results.contains(where: { $0.state == .blocked }) { return .blocked }
        return .unsupported
    }

    public var overallStateLabel: String {
        isBuiltin ? "内置原生" : overallState.rawValue
    }

    public var hasBlockedFeature: Bool {
        results.contains { $0.state == .blocked }
    }

    public var hasUnsupportedPowerMode: Bool {
        powerModeState == .unsupported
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

    /// Detailed reply classification, preserving the difference between an unsupported VCP
    /// and a broken/unreachable reply.
    public enum ReplyParseResult: Equatable {
        case supported(DDCReading)
        case unsupported(resultCode: UInt8)
        case corrupt
    }

    /// Parses an 11-byte DDC/CI Get VCP Feature reply with three-state semantics.
    ///
    /// Header and checksum must be valid. A valid reply with `reply[3] == 0x00` is
    /// `.supported`; a valid reply with any non-zero result code (e.g. 0x01 Unsupported VCP)
    /// is `.unsupported`; anything else (short/all-zero/corrupt header/checksum) is `.corrupt`.
    public static func parseFeatureReply(_ reply: [UInt8], command: UInt8) -> ReplyParseResult {
        guard reply.count >= 11 else { return .corrupt }
        // All-zero or all-0xFF replies are bus noise, not valid DDC frames.
        if reply.allSatisfy({ $0 == 0x00 }) { return .corrupt }
        guard reply[0] == 0x6E, reply[1] == 0x88, reply[2] == 0x02, reply[4] == command else {
            return .corrupt
        }
        let expected = checksum(seed: 0x50, bytes: reply[0..<10])
        guard reply[10] == expected else { return .corrupt }
        let resultCode = reply[3]
        guard resultCode == 0x00 else {
            return .unsupported(resultCode: resultCode)
        }
        let maximum = UInt16(reply[6]) << 8 | UInt16(reply[7])
        let current = UInt16(reply[8]) << 8 | UInt16(reply[9])
        return .supported(DDCReading(current: current, maximum: maximum))
    }

    /// Alias kept for readability at call sites.
    public static func parseReplyDetailed(_ reply: [UInt8], command: UInt8) -> ReplyParseResult {
        parseFeatureReply(reply, command: command)
    }

    /// Parses an 11-byte DDC/CI Get VCP Feature reply.
    /// Returns a reading only for valid `supported` replies; kept for compatibility.
    public static func parseReply(_ reply: [UInt8], command: UInt8) -> DDCReading? {
        guard case .supported(let reading) = parseFeatureReply(reply, command: command) else {
            return nil
        }
        return reading
    }
}

public protocol DDCTransport: AnyObject {
    func readVCP(_ command: UInt8) -> DDCReading?
    func writeVCP(_ command: UInt8, value: UInt16) -> Bool
    func probeVCP(_ command: UInt8) -> DDCFeatureProbeResult
    func close()
}

public extension DDCTransport {
    /// Default probe fallback for simple transports/mocks. Real transports override this
    /// to distinguish unsupported replies from blocked channels.
    func probeVCP(_ command: UInt8) -> DDCFeatureProbeResult {
        if let reading = readVCP(command) {
            return .supported(vcpCode: command, reading: reading)
        }
        return .blocked(vcpCode: command, detail: "无法读取 VCP 功能码，DDC 通道不可用")
    }
}
