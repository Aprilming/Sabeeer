import CoreGraphics
import Foundation
import IOKit

/// Metadata exposed by one IOAVService candidate, used to match it to an online display.
public struct DDCServiceCandidate: Equatable {
    public let productName: String
    public let serialNumber: Int64
    public let edidUUID: String
    public let manufacturerID: String
    public let displayID: UInt32?

    public init(
        productName: String = "",
        serialNumber: Int64 = 0,
        edidUUID: String = "",
        manufacturerID: String = "",
        displayID: UInt32? = nil
    ) {
        self.productName = productName
        self.serialNumber = serialNumber
        self.edidUUID = edidUUID
        self.manufacturerID = manufacturerID
        self.displayID = displayID
    }
}

/// Verifiable matching policy between online external displays and IOAVService candidates.
/// Candidate order is never used as evidence in multi-display setups.
public enum DDCMatchingPolicy {
    public static func decodePNPVendorID(_ manufacturerID: String) -> UInt32? {
        let letters = Array(manufacturerID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().prefix(3))
        guard letters.count == 3 else { return nil }
        var values: [UInt32] = []
        for letter in letters {
            guard let ascii = letter.asciiValue, ascii >= 65, ascii <= 90 else { return nil }
            values.append(UInt32(ascii - 64))
        }
        return (values[0] << 10) | (values[1] << 5) | values[2]
    }

    public static func matchScore(display: DisplayDescriptor, candidate: DDCServiceCandidate) -> Int {
        var score = 0

        if let candidateDisplayID = candidate.displayID, candidateDisplayID == display.displayID {
            score += 6
        }
        if candidate.serialNumber != 0, Int64(display.serialNumber) == candidate.serialNumber {
            score += 4
        }
        if edidPrefixMatches(display: display, edidUUID: candidate.edidUUID) {
            score += 4
        }

        let nameMatches = namesMatch(displayName: display.name, productName: candidate.productName)
        if nameMatches {
            score += 2
        }
        if let vendor = decodePNPVendorID(candidate.manufacturerID), vendor == display.vendorNumber {
            if nameMatches {
                score += 3
            }
        }
        return score
    }

    /// Returns `stableID -> candidate index` for matches with unambiguous verifiable evidence.
    /// If there is no evidence, only a single external display plus a single candidate may
    /// fall back to the sole pairing; otherwise the display is left for software fallback.
    public static func match(
        displays: [DisplayDescriptor],
        candidates: [DDCServiceCandidate]
    ) -> [String: Int] {
        let externals = displays.filter { !$0.isBuiltin }
        guard !externals.isEmpty, !candidates.isEmpty else { return [:] }

        var result: [String: Int] = [:]
        var usedCandidates = Set<Int>()

        for display in externals {
            let scored = candidates.enumerated()
                .map { (index: $0.offset, score: matchScore(display: display, candidate: $0.element)) }
                .filter { $0.score > 0 }
            guard let maxScore = scored.map(\.score).max() else { continue }
            let top = scored.filter { $0.score == maxScore }
            // Multiple equally plausible candidates means there is no verifiable evidence.
            guard top.count == 1 else { continue }
            let candidateIndex = top[0].index
            guard !usedCandidates.contains(candidateIndex) else { continue }
            result[display.stableID] = candidateIndex
            usedCandidates.insert(candidateIndex)
        }

        // Unique fallback: only when exactly one online external display and exactly one
        // non-builtin IOAVService candidate exist, so no ordering ambiguity is possible.
        if result.isEmpty, externals.count == 1, candidates.count == 1 {
            result[externals[0].stableID] = 0
        }
        return result
    }

    private static func namesMatch(displayName: String, productName: String) -> Bool {
        let lhs = displayName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rhs = productName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        return lhs.contains(rhs) || rhs.contains(lhs)
    }

    private static func edidPrefixMatches(display: DisplayDescriptor, edidUUID: String) -> Bool {
        let normalized = edidUUID
            .uppercased()
            .filter { $0.isHexDigit }
        guard normalized.count >= 8 else { return false }
        let vendorHex = String(format: "%04X", display.vendorNumber)
        let productHex = String(
            format: "%02X%02X",
            display.modelNumber & 0xFF,
            (display.modelNumber >> 8) & 0xFF
        )
        return normalized.hasPrefix(vendorHex + productHex)
    }
}

enum DDCTransportFactory {
    static func makeTransports(for descriptors: [DisplayDescriptor]) -> [String: DDCTransport] {
        #if arch(arm64)
        return AppleSiliconDDCProvider.shared.makeTransports(for: descriptors)
        #elseif arch(x86_64)
        return IntelDDCProvider.shared.makeTransports(for: descriptors)
        #else
        return [:]
        #endif
    }
}

#if arch(arm64)

/// Apple Silicon DDC/CI transport backed by the private `IOAVService` symbols,
/// loaded dynamically through `dlopen`/`dlsym`.
final class AppleSiliconDDCProvider {
    typealias CreateFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    typealias WriteFn = @convention(c) (UnsafeMutableRawPointer?, UInt32, UInt32, UnsafeMutablePointer<UInt8>?, UInt32) -> IOReturn
    typealias ReadFn = @convention(c) (UnsafeMutableRawPointer?, UInt32, UInt32, UnsafeMutablePointer<UInt8>?, UInt32) -> IOReturn

    static let shared = AppleSiliconDDCProvider()

    private let handle: UnsafeMutableRawPointer?
    private let createFn: CreateFn?
    private let writeFn: WriteFn?
    private let readFn: ReadFn?

    private init() {
        let loaded = dlopen("/System/Library/Frameworks/IOKit.framework/Versions/A/IOKit", RTLD_LAZY)
            ?? dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
        self.handle = loaded
        if let loaded {
            self.createFn = Self.load(loaded, "IOAVServiceCreateWithService", as: CreateFn.self)
            self.writeFn = Self.load(loaded, "IOAVServiceWriteI2C", as: WriteFn.self)
            self.readFn = Self.load(loaded, "IOAVServiceReadI2C", as: ReadFn.self)
        } else {
            self.createFn = nil
            self.writeFn = nil
            self.readFn = nil
        }
    }

    private static func load<T>(_ handle: UnsafeMutableRawPointer, _ name: String, as type: T.Type) -> T? {
        guard let symbol = dlsym(handle, name) else { return nil }
        return unsafeBitCast(symbol, to: T.self)
    }

    private struct ServiceCandidate {
        let info: DDCServiceCandidate
        let service: UnsafeMutableRawPointer?
    }

    func makeTransports(for descriptors: [DisplayDescriptor]) -> [String: DDCTransport] {
        guard let createFn, let writeFn, let readFn else { return [:] }
        let externals = descriptors.filter { !$0.isBuiltin }
        guard !externals.isEmpty else { return [:] }
        let candidates = enumerateCandidates(createFn: createFn)
        guard !candidates.isEmpty else { return [:] }

        let mapping = DDCMatchingPolicy.match(
            displays: descriptors,
            candidates: candidates.map(\.info)
        )

        var result: [String: DDCTransport] = [:]
        var usedCandidates = Set<Int>()
        for descriptor in externals {
            guard let candidateIndex = mapping[descriptor.stableID],
                  candidateIndex < candidates.count,
                  let service = candidates[candidateIndex].service else { continue }
            let transport = AppleSiliconDDCTransport(service: service, writeFn: writeFn, readFn: readFn)
            result[descriptor.stableID] = transport
            usedCandidates.insert(candidateIndex)
        }

        for (index, candidate) in candidates.enumerated() where !usedCandidates.contains(index) {
            if let service = candidate.service {
                Unmanaged<CFTypeRef>.fromOpaque(UnsafeRawPointer(service)).release()
            }
        }
        return result
    }

    private func enumerateCandidates(createFn: CreateFn) -> [ServiceCandidate] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var candidates: [ServiceCandidate] = []
        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != 0 else { break }
            defer { IOObjectRelease(entry) }

            let location = Self.propertyString(entry, "Location", recursive: true)
            guard location == "External" else { continue }

            var productName = ""
            var serialNumber: Int64 = 0
            var manufacturerID = ""
            if let attributes = IORegistryEntrySearchCFProperty(
                entry,
                kIOServicePlane,
                "DisplayAttributes" as CFString,
                kCFAllocatorDefault,
                IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
            ) as? NSDictionary,
               let productAttributes = attributes.value(forKey: "ProductAttributes") as? NSDictionary {
                if let name = productAttributes.value(forKey: "ProductName") as? String {
                    productName = name
                }
                if let serial = productAttributes.value(forKey: "SerialNumber") as? NSNumber {
                    serialNumber = serial.int64Value
                }
                if let manufacturer = productAttributes.value(forKey: "ManufacturerID") as? String {
                    manufacturerID = manufacturer
                }
            }

            let edidUUID = IORegistryEntrySearchCFProperty(
                entry,
                kIOServicePlane,
                "EDID UUID" as CFString,
                kCFAllocatorDefault,
                IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
            ) as? String ?? ""

            let displayID = Self.propertyNumber(entry, "DisplayID", recursive: true)?.uint32Value
                ?? Self.propertyNumber(entry, "CGDisplayID", recursive: true)?.uint32Value

            let info = DDCServiceCandidate(
                productName: productName,
                serialNumber: serialNumber,
                edidUUID: edidUUID,
                manufacturerID: manufacturerID,
                displayID: displayID
            )

            var service: UnsafeMutableRawPointer?
            if let unmanaged = createFn(kCFAllocatorDefault, entry) {
                let serviceRef = unmanaged.takeRetainedValue()
                service = Unmanaged<CFTypeRef>.passUnretained(serviceRef).toOpaque()
            }
            candidates.append(ServiceCandidate(info: info, service: service))
        }
        return candidates
    }

    private static func propertyString(_ entry: io_service_t, _ key: String, recursive: Bool) -> String? {
        propertyValue(entry, key, recursive: recursive) as? String
    }

    private static func propertyNumber(_ entry: io_service_t, _ key: String, recursive: Bool) -> NSNumber? {
        propertyValue(entry, key, recursive: recursive) as? NSNumber
    }

    private static func propertyValue(_ entry: io_service_t, _ key: String, recursive: Bool) -> Any? {
        let options = recursive ? IOOptionBits(kIORegistryIterateRecursively) : IOOptionBits(0)
        guard let unmanaged = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, options) else {
            return nil
        }
        return unmanaged.takeRetainedValue()
    }
}

/// Detailed I2C failure classification used to produce `blocked` probe results with a
/// human-readable reason.
enum DDCTransportFailure: Error, Equatable {
    case noChannel
    case writeFailed(IOReturn)
    case readFailed(IOReturn)
    case timeout

    var detail: String {
        switch self {
        case .noChannel:
            return "无匹配 IOAVService/I2C 通道"
        case .writeFailed(let code):
            return String(format: "I2C 写入失败（IOReturn 0x%08X）", UInt32(bitPattern: code))
        case .readFailed(let code):
            return String(format: "I2C 读取失败（IOReturn 0x%08X）", UInt32(bitPattern: code))
        case .timeout:
            return "等待显示器 DDC 回包超时"
        }
    }
}

enum DDCTransportProbeSupport {
    static func classifyFailure(_ code: IOReturn, isRead: Bool) -> DDCTransportFailure {
        if code == kIOReturnTimeout || code == kIOReturnNotResponding {
            return .timeout
        }
        return isRead ? .readFailed(code) : .writeFailed(code)
    }

    static func makeResult(
        command: UInt8,
        reply: [UInt8],
        probedAt: Date = Date()
    ) -> DDCFeatureProbeResult {
        let name = DDCVCP.displayName(for: command)
        switch DDCWire.parseFeatureReply(reply, command: command) {
        case .supported(let reading):
            return DDCFeatureProbeResult(
                vcpCode: command,
                name: name,
                state: .supported,
                reading: reading,
                detail: String(format: "VCP 0x%02X 读取成功", command),
                probedAt: probedAt
            )
        case .unsupported(let resultCode):
            return DDCFeatureProbeResult(
                vcpCode: command,
                name: name,
                state: .unsupported,
                reading: nil,
                detail: String(format: "显示器返回不支持该 VCP（结果码 0x%02X）", resultCode),
                probedAt: probedAt
            )
        case .corrupt:
            return DDCFeatureProbeResult(
                vcpCode: command,
                name: name,
                state: .blocked,
                reading: nil,
                detail: "DDC 回包损坏、校验和错误或全零",
                probedAt: probedAt
            )
        }
    }

    static func blockedResult(
        command: UInt8,
        failure: DDCTransportFailure,
        probedAt: Date = Date()
    ) -> DDCFeatureProbeResult {
        DDCFeatureProbeResult(
            vcpCode: command,
            name: DDCVCP.displayName(for: command),
            state: .blocked,
            reading: nil,
            detail: failure.detail,
            probedAt: probedAt
        )
    }
}

final class AppleSiliconDDCTransport: DDCTransport {
    private static let ddcAddress7Bit: UInt32 = 0x37
    private static let ddcDataAddress: UInt32 = 0x51

    private var service: UnsafeMutableRawPointer?
    private let writeFn: AppleSiliconDDCProvider.WriteFn
    private let readFn: AppleSiliconDDCProvider.ReadFn

    init(
        service: UnsafeMutableRawPointer,
        writeFn: @escaping AppleSiliconDDCProvider.WriteFn,
        readFn: @escaping AppleSiliconDDCProvider.ReadFn
    ) {
        self.service = service
        self.writeFn = writeFn
        self.readFn = readFn
    }

    deinit {
        close()
    }

    func close() {
        if let service {
            self.service = nil
            Unmanaged<CFTypeRef>.fromOpaque(UnsafeRawPointer(service)).release()
        }
    }

    func readVCP(_ command: UInt8) -> DDCReading? {
        let result = probeVCP(command)
        return result.state == .supported ? result.reading : nil
    }

    func writeVCP(_ command: UInt8, value: UInt16) -> Bool {
        guard service != nil else { return false }
        let packet = DDCWire.appleSiliconWritePacket(command: command, value: value)
        if case .success = perform(packet: packet, expectsReply: false) {
            return true
        }
        return false
    }

    func probeVCP(_ command: UInt8) -> DDCFeatureProbeResult {
        guard service != nil else {
            return DDCTransportProbeSupport.blockedResult(command: command, failure: .noChannel)
        }
        let packet = DDCWire.appleSiliconReadPacket(command: command)
        switch perform(packet: packet, expectsReply: true) {
        case .failure(let failure):
            return DDCTransportProbeSupport.blockedResult(command: command, failure: failure)
        case .success(let reply):
            return DDCTransportProbeSupport.makeResult(command: command, reply: reply)
        }
    }

    private func perform(packet: [UInt8], expectsReply: Bool) -> Result<[UInt8], DDCTransportFailure> {
        guard let service else { return .failure(.noChannel) }
        var packet = packet
        var lastFailure: DDCTransportFailure = .timeout
        for attempt in 0..<3 {
            usleep(10_000)
            let writeResult = packet.withUnsafeMutableBufferPointer { buffer in
                writeFn(
                    service,
                    Self.ddcAddress7Bit,
                    Self.ddcDataAddress,
                    buffer.baseAddress,
                    UInt32(buffer.count)
                )
            }
            if writeResult != kIOReturnSuccess {
                lastFailure = DDCTransportProbeSupport.classifyFailure(writeResult, isRead: false)
                if attempt == 2 { return .failure(lastFailure) }
                usleep(15_000)
                continue
            }
            guard expectsReply else { return .success([]) }
            usleep(35_000)
            var reply = [UInt8](repeating: 0, count: 11)
            let readResult = reply.withUnsafeMutableBufferPointer { buffer in
                readFn(service, Self.ddcAddress7Bit, 0, buffer.baseAddress, UInt32(buffer.count))
            }
            if readResult == kIOReturnSuccess {
                return .success(reply)
            }
            lastFailure = DDCTransportProbeSupport.classifyFailure(readResult, isRead: true)
            usleep(15_000)
        }
        return .failure(lastFailure)
    }
}

#elseif arch(x86_64)

import IOKit.i2c

/// Intel DDC/CI transport using the public IOKit I2C interface on the display's framebuffer.
final class IntelDDCProvider {
    private typealias ServicePortFn = @convention(c) (CGDirectDisplayID) -> io_service_t

    static let shared = IntelDDCProvider()

    private let handle: UnsafeMutableRawPointer?
    private let servicePortFn: ServicePortFn?

    private init() {
        let loaded = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY)
        self.handle = loaded
        if let loaded, let symbol = dlsym(loaded, "CGDisplayIOServicePort") {
            self.servicePortFn = unsafeBitCast(symbol, to: ServicePortFn.self)
        } else {
            self.servicePortFn = nil
        }
    }

    func makeTransports(for descriptors: [DisplayDescriptor]) -> [String: DDCTransport] {
        guard let servicePortFn else { return [:] }
        var result: [String: DDCTransport] = [:]
        for descriptor in descriptors where !descriptor.isBuiltin {
            let framebuffer = servicePortFn(descriptor.displayID)
            guard framebuffer != 0 else { continue }
            defer { IOObjectRelease(framebuffer) }

            var interfaceCount: IOItemCount = 0
            guard IOFBGetI2CInterfaceCount(framebuffer, &interfaceCount) == KERN_SUCCESS, interfaceCount > 0 else {
                continue
            }

            for bus in 0..<interfaceCount {
                var interface: io_service_t = 0
                guard IOFBCopyI2CInterfaceForBus(framebuffer, IOOptionBits(bus), &interface) == KERN_SUCCESS else {
                    continue
                }
                var connect: IOI2CConnectRef?
                let openResult = IOI2CInterfaceOpen(interface, 0, &connect)
                IOObjectRelease(interface)
                if openResult == KERN_SUCCESS, let connect {
                    result[descriptor.stableID] = IntelDDCTransport(connect: connect, sendAddress: 0x37 << 1)
                    break
                }
            }
        }
        return result
    }
}

final class IntelDDCTransport: DDCTransport {
    private var connect: IOI2CConnectRef?
    private let sendAddress: UInt32

    init(connect: IOI2CConnectRef, sendAddress: UInt32) {
        self.connect = connect
        self.sendAddress = sendAddress
    }

    deinit {
        close()
    }

    func close() {
        if let connect {
            self.connect = nil
            IOI2CInterfaceClose(connect, 0)
        }
    }

    func readVCP(_ command: UInt8) -> DDCReading? {
        let result = probeVCP(command)
        return result.state == .supported ? result.reading : nil
    }

    func writeVCP(_ command: UInt8, value: UInt16) -> Bool {
        let packet = DDCWire.standardWritePacket(command: command, value: value)
        if case .success = perform(packet: packet, replyCount: 0) {
            return true
        }
        return false
    }

    func probeVCP(_ command: UInt8) -> DDCFeatureProbeResult {
        let packet = DDCWire.standardReadPacket(command: command)
        switch perform(packet: packet, replyCount: 11) {
        case .failure(let failure):
            return DDCTransportProbeSupport.blockedResult(command: command, failure: failure)
        case .success(let reply):
            return DDCTransportProbeSupport.makeResult(command: command, reply: reply)
        }
    }

    private func perform(packet: [UInt8], replyCount: Int) -> Result<[UInt8], DDCTransportFailure> {
        guard let connect else { return .failure(.noChannel) }
        var sendBuffer = packet
        var replyBuffer = [UInt8](repeating: 0, count: max(replyCount, 1))
        var request = IOI2CRequest()
        request.sendTransactionType = UInt32(kIOI2CSimpleTransactionType)
        request.replyTransactionType = replyCount > 0
            ? UInt32(kIOI2CDDCciReplyTransactionType)
            : UInt32(kIOI2CNoTransactionType)
        request.sendAddress = sendAddress
        request.replyAddress = sendAddress
        request.sendBytes = UInt32(packet.count)
        request.replyBytes = UInt32(replyCount)

        let result: IOReturn = sendBuffer.withUnsafeMutableBufferPointer { sendPointer in
            replyBuffer.withUnsafeMutableBufferPointer { replyPointer in
                request.sendBuffer = vm_address_t(UInt(bitPattern: sendPointer.baseAddress))
                request.replyBuffer = vm_address_t(UInt(bitPattern: replyPointer.baseAddress))
                return IOI2CSendRequest(connect, 0, &request)
            }
        }
        let effectiveResult = result == kIOReturnSuccess ? request.result : result
        guard result == kIOReturnSuccess, effectiveResult == kIOReturnSuccess else {
            let failure = DDCTransportProbeSupport.classifyFailure(
                effectiveResult,
                isRead: replyCount > 0
            )
            return .failure(failure)
        }
        return .success(replyCount > 0 ? replyBuffer : [])
    }
}

#endif
