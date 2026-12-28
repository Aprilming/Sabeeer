import CoreGraphics
import Foundation
import MacSaberShared
@testable import ModuleDisplayControl
import Testing

// MARK: - Shared helpers

private func makeDescriptor(
    id: CGDirectDisplayID = 2,
    stableID: String = "EXT-1",
    name: String = "Cheap Monitor",
    isBuiltin: Bool = false,
    isMain: Bool = false
) -> DisplayDescriptor {
    DisplayDescriptor(
        displayID: id,
        stableID: stableID,
        name: name,
        isBuiltin: isBuiltin,
        isMain: isMain,
        pixelWidth: 2560,
        pixelHeight: 1440
    )
}

private func makeReply(
    command: UInt8,
    resultCode: UInt8 = 0x00,
    maximum: UInt16 = 100,
    current: UInt16 = 50
) -> [UInt8] {
    var reply: [UInt8] = [
        0x6E,
        0x88,
        0x02,
        resultCode,
        command,
        0x00,
        UInt8((maximum >> 8) & 0xFF),
        UInt8(maximum & 0xFF),
        UInt8((current >> 8) & 0xFF),
        UInt8(current & 0xFF),
        0x00,
    ]
    reply[10] = DDCWire.checksum(seed: 0x50, bytes: reply[0..<10])
    return reply
}

private func powerResult(
    _ current: UInt16?,
    state: DDCFeatureSupportState = .supported,
    detail: String? = nil
) -> DDCFeatureProbeResult {
    switch state {
    case .supported:
        return .supported(
            vcpCode: DDCVCP.powerMode,
            reading: DDCReading(current: current ?? 0, maximum: 5),
            detail: detail
        )
    case .unsupported:
        return .unsupported(vcpCode: DDCVCP.powerMode, detail: detail)
    case .blocked:
        return .blocked(vcpCode: DDCVCP.powerMode, detail: detail ?? "I2C 失败")
    }
}

// MARK: - Config backward compatibility

struct DisplaySleepConfigTests {
    @Test func defaultsAreBackwardCompatible() throws {
        let config = DisplayControlConfig()
        #expect(config.sleepPowerOffEnabled == false)
        #expect(config.sleepPowerOffMode == .standby)
        #expect(config.sleepPollingEnabled == false)

        let decoded = try JSONDecoder().decode(DisplayControlConfig.self, from: Data("{}".utf8))
        #expect(decoded == config)
    }

    @Test func legacyJSONWithoutSleepFieldsUsesDefaults() throws {
        let json = """
        { "enabled": false, "showInMenuBar": false, "allowSoftwareFallback": false }
        """
        let decoded = try JSONDecoder().decode(DisplayControlConfig.self, from: Data(json.utf8))
        #expect(decoded.enabled == false)
        #expect(decoded.showInMenuBar == false)
        #expect(decoded.allowSoftwareFallback == false)
        #expect(decoded.sleepPowerOffEnabled == false)
        #expect(decoded.sleepPowerOffMode == .standby)
        #expect(decoded.sleepPollingEnabled == false)
    }

    @Test func sleepFieldsRoundTripAndDecodePartial() throws {
        var config = DisplayControlConfig()
        config.sleepPowerOffEnabled = true
        config.sleepPowerOffMode = .off
        config.sleepPollingEnabled = true
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(DisplayControlConfig.self, from: data)
        #expect(decoded == config)
        #expect(decoded.sleepPowerOffMode == .off)
        #expect(decoded.sleepPowerOffEnabled == true)
        #expect(decoded.sleepPollingEnabled == true)

        let partial = try JSONDecoder().decode(
            DisplayControlConfig.self,
            from: Data(#"{ "sleepPowerOffMode": "off" }"#.utf8)
        )
        #expect(partial.sleepPowerOffMode == .off)
        #expect(partial.sleepPowerOffEnabled == false)
        #expect(partial.sleepPollingEnabled == false)
    }

    @Test func sleepPowerModeMapsToDDCValues() {
        #expect(DisplaySleepPowerMode.standby.ddcValue == 0x04)
        #expect(DisplaySleepPowerMode.off.ddcValue == 0x05)
        #expect(DisplaySleepPowerMode.allCases == [.standby, .off])
        #expect(DDCPowerMode.on.rawValue == 0x01)
        #expect(DDCPowerMode.standby.rawValue == 0x04)
        #expect(DDCPowerMode.off.rawValue == 0x05)
        #expect(DisplaySleepPowerMode(rawValue: "standby") == .standby)
        #expect(DisplaySleepPowerMode(rawValue: "off") == .off)
    }
}

// MARK: - Three-state DDC parsing

struct DDCThreeStateProtocolTests {
    @Test func vcpCodesIncludeBrightnessContrastPowerAndInput() {
        #expect(DDCVCP.brightness == 0x10)
        #expect(DDCVCP.contrast == 0x12)
        #expect(DDCVCP.powerMode == 0xD6)
        #expect(DDCVCP.inputSource == 0x60)
        #expect(DDCVCP.probeOrder == [0x10, 0x12, 0xD6, 0x60])
        #expect(DDCFeatureSupportState.supported.rawValue == "supported")
        #expect(DDCFeatureSupportState.unsupported.rawValue == "unsupported")
        #expect(DDCFeatureSupportState.blocked.rawValue == "blocked")
    }

    @Test func validReplyWithZeroResultCodeIsSupported() {
        let reply = makeReply(command: 0x10, resultCode: 0x00, maximum: 100, current: 42)
        let parsed = DDCWire.parseFeatureReply(reply, command: 0x10)
        #expect(parsed == .supported(DDCReading(current: 42, maximum: 100)))
        #expect(DDCWire.parseReply(reply, command: 0x10) == DDCReading(current: 42, maximum: 100))
    }

    @Test func validReplyWithNonZeroResultCodeIsUnsupported() {
        let reply = makeReply(command: 0xD6, resultCode: 0x01)
        let parsed = DDCWire.parseFeatureReply(reply, command: 0xD6)
        #expect(parsed == .unsupported(resultCode: 0x01))
        // Compatibility API must not pretend a reading exists.
        #expect(DDCWire.parseReply(reply, command: 0xD6) == nil)

        let otherCode = makeReply(command: 0x12, resultCode: 0x07)
        #expect(DDCWire.parseFeatureReply(otherCode, command: 0x12) == .unsupported(resultCode: 0x07))
    }

    @Test func corruptAndAllZeroRepliesAreCorrupt() {
        let valid = makeReply(command: 0x10)

        var badChecksum = valid
        badChecksum[10] ^= 0xFF
        #expect(DDCWire.parseFeatureReply(badChecksum, command: 0x10) == .corrupt)

        var badHeader = valid
        badHeader[0] = 0x00
        #expect(DDCWire.parseFeatureReply(badHeader, command: 0x10) == .corrupt)

        #expect(DDCWire.parseFeatureReply(valid, command: 0x12) == .corrupt)
        #expect(DDCWire.parseFeatureReply(Array(valid.prefix(10)), command: 0x10) == .corrupt)
        #expect(DDCWire.parseFeatureReply([UInt8](repeating: 0, count: 11), command: 0x10) == .corrupt)
        #expect(DDCWire.parseReply([UInt8](repeating: 0, count: 11), command: 0x10) == nil)
    }

    @Test func probeResultExposesDetailAndErrorMessageOnlyWhenBlocked() {
        let supported = DDCFeatureProbeResult.supported(
            vcpCode: 0x10,
            reading: DDCReading(current: 30, maximum: 100),
            detail: "ok"
        )
        #expect(supported.state == .supported)
        #expect(supported.errorMessage == nil)
        #expect(supported.detail == "ok")
        #expect(supported.name == "亮度")

        let unsupported = DDCFeatureProbeResult.unsupported(vcpCode: 0xD6)
        #expect(unsupported.state == .unsupported)
        #expect(unsupported.errorMessage == nil)
        #expect(unsupported.detail != nil)

        let blocked = DDCFeatureProbeResult.blocked(vcpCode: 0x60, detail: "无匹配 IOAVService/I2C 通道")
        #expect(blocked.state == .blocked)
        #expect(blocked.errorMessage == "无匹配 IOAVService/I2C 通道")
        #expect(blocked.reading == nil)
    }

    @Test func diagnosticsOverallStateAndHelpers() {
        let supported = DisplayDDCDiagnostics(
            stableID: "EXT",
            results: [
                .unsupported(vcpCode: 0x10),
                .blocked(vcpCode: 0x12, detail: "bad"),
                .supported(vcpCode: 0xD6, reading: DDCReading(current: 1, maximum: 5)),
                .supported(vcpCode: 0x60, reading: DDCReading(current: 1, maximum: 10)),
            ]
        )
        #expect(supported.overallState == .supported)
        #expect(supported.overallStateLabel == "supported")
        #expect(supported.brightnessState == .unsupported)
        #expect(supported.contrastState == .blocked)
        #expect(supported.powerModeState == .supported)
        #expect(supported.inputSourceState == .supported)
        #expect(supported.hasBlockedFeature == true)
        #expect(supported.hasUnsupportedPowerMode == false)

        let allUnsupported = DisplayDDCDiagnostics(
            stableID: "EXT",
            results: [
                .unsupported(vcpCode: 0x10),
                .unsupported(vcpCode: 0x12),
                .unsupported(vcpCode: 0xD6),
                .unsupported(vcpCode: 0x60),
            ]
        )
        #expect(allUnsupported.overallState == .unsupported)
        #expect(allUnsupported.hasUnsupportedPowerMode == true)

        let blockedOnly = DisplayDDCDiagnostics(
            stableID: "EXT",
            results: [.blocked(vcpCode: 0x10, detail: "x")]
        )
        #expect(blockedOnly.overallState == .blocked)

        let builtin = DisplayDDCDiagnostics(stableID: "BUILTIN", isBuiltin: true)
        #expect(builtin.overallStateLabel == "内置原生")
    }
}

// MARK: - Transport / hardware service probing

private final class MockDDCTransport: DDCTransport {
    var results: [UInt8: DDCFeatureProbeResult]
    var probedCommands: [UInt8] = []
    var writtenValues: [(command: UInt8, value: UInt16)] = []
    var isClosed = false
    var closeCount = 0
    var writeSucceeds = true

    init(results: [UInt8: DDCFeatureProbeResult]) {
        self.results = results
    }

    func readVCP(_ command: UInt8) -> DDCReading? {
        let result = probeVCP(command)
        return result.state == .supported ? result.reading : nil
    }

    func writeVCP(_ command: UInt8, value: UInt16) -> Bool {
        writtenValues.append((command, value))
        return writeSucceeds
    }

    func probeVCP(_ command: UInt8) -> DDCFeatureProbeResult {
        probedCommands.append(command)
        return results[command] ?? .blocked(vcpCode: command, detail: "mock blocked")
    }

    func close() {
        isClosed = true
        closeCount += 1
    }
}

private final class LegacyOnlyTransport: DDCTransport {
    var reading: DDCReading?
    func readVCP(_ command: UInt8) -> DDCReading? { reading }
    func writeVCP(_ command: UInt8, value: UInt16) -> Bool { true }
    func close() {}
}

struct DDCProbeAggregationTests {
    @Test func probeSequentiallyProbesAllFourVCPsAndBuildsDiagnostics() {
        let descriptor = makeDescriptor()
        let mock = MockDDCTransport(results: [
            DDCVCP.brightness: .supported(
                vcpCode: DDCVCP.brightness,
                reading: DDCReading(current: 60, maximum: 100)
            ),
            DDCVCP.contrast: .unsupported(vcpCode: DDCVCP.contrast),
            DDCVCP.powerMode: .supported(
                vcpCode: DDCVCP.powerMode,
                reading: DDCReading(current: 1, maximum: 5)
            ),
            DDCVCP.inputSource: .blocked(vcpCode: DDCVCP.inputSource, detail: "timeout"),
        ])
        var providerCalls = 0
        let service = DisplayHardwareService(
            transportProvider: { _ in
                providerCalls += 1
                return [descriptor.stableID: mock]
            },
            queue: DispatchQueue(label: "test.probe.queue")
        )

        let result = service.probeSynchronously(descriptor: descriptor)
        #expect(mock.probedCommands == [0x10, 0x12, 0xD6, 0x60])
        #expect(providerCalls == 1)
        #expect(mock.isClosed == false)
        #expect(result.stableID == descriptor.stableID)
        #expect(result.brightness == DDCReading(current: 60, maximum: 100))
        #expect(result.contrast == nil)

        let diagnostics = result.diagnostics
        #expect(diagnostics?.stableID == descriptor.stableID)
        #expect(diagnostics?.displayName == descriptor.name)
        #expect(diagnostics?.results.map(\.vcpCode) == [0x10, 0x12, 0xD6, 0x60])
        #expect(diagnostics?.brightnessState == .supported)
        #expect(diagnostics?.contrastState == .unsupported)
        #expect(diagnostics?.powerModeState == .supported)
        #expect(diagnostics?.inputSourceState == .blocked)
        #expect(diagnostics?.overallState == .supported)
    }

    @Test func probeWithoutTransportMarksAllVCPsBlocked() {
        let descriptor = makeDescriptor()
        let service = DisplayHardwareService(
            transportProvider: { _ in [:] },
            queue: DispatchQueue(label: "test.probe.nochannel")
        )
        let result = service.probeSynchronously(descriptor: descriptor)
        let diagnostics = result.diagnostics
        #expect(diagnostics?.results.count == 4)
        #expect(diagnostics?.results.allSatisfy { $0.state == .blocked } == true)
        #expect(diagnostics?.results.allSatisfy { ($0.detail ?? "").contains("无匹配") } == true)
        #expect(diagnostics?.overallState == .blocked)
        #expect(result.brightness == nil)
        #expect(result.contrast == nil)
    }

    @Test func probeClosesTransportOnlyWhenNoVCPIsSupported() {
        let descriptor = makeDescriptor()
        let mock = MockDDCTransport(results: [
            DDCVCP.brightness: .unsupported(vcpCode: DDCVCP.brightness),
            DDCVCP.contrast: .unsupported(vcpCode: DDCVCP.contrast),
            DDCVCP.powerMode: .unsupported(vcpCode: DDCVCP.powerMode),
            DDCVCP.inputSource: .blocked(vcpCode: DDCVCP.inputSource, detail: "bad"),
        ])
        var providerCalls = 0
        let service = DisplayHardwareService(
            transportProvider: { _ in
                providerCalls += 1
                return [descriptor.stableID: mock]
            },
            queue: DispatchQueue(label: "test.probe.close")
        )
        _ = service.probeSynchronously(descriptor: descriptor)
        #expect(mock.isClosed == true)
        // A second probe recreates the transport because none was usable.
        _ = service.probeSynchronously(descriptor: descriptor)
        #expect(providerCalls == 2)
    }

    @Test func singleVCPProbeAndPowerWriteUseCachedTransport() {
        let descriptor = makeDescriptor()
        let mock = MockDDCTransport(results: [
            DDCVCP.powerMode: .supported(
                vcpCode: DDCVCP.powerMode,
                reading: DDCReading(current: 1, maximum: 5)
            ),
            DDCVCP.brightness: .supported(
                vcpCode: DDCVCP.brightness,
                reading: DDCReading(current: 80, maximum: 100)
            ),
        ])
        var providerCalls = 0
        let service = DisplayHardwareService(
            transportProvider: { _ in
                providerCalls += 1
                return [descriptor.stableID: mock]
            },
            queue: DispatchQueue(label: "test.probe.single")
        )
        _ = service.probeSynchronously(descriptor: descriptor)
        #expect(providerCalls == 1)

        let probe = service.probeVCPSynchronously(DDCVCP.powerMode, descriptor: descriptor)
        #expect(probe.state == .supported)
        #expect(probe.reading?.current == 1)
        #expect(providerCalls == 1)

        #expect(service.writeVCP(DDCVCP.powerMode, value: DDCPowerMode.standby.rawValue, descriptor: descriptor))
        #expect(mock.writtenValues.last?.command == 0xD6)
        #expect(mock.writtenValues.last?.value == 0x04)
    }

    @Test func refreshTransportClosesOldTransportAndRebuildsNewOne() {
        let descriptor = makeDescriptor()
        let old = MockDDCTransport(results: [
            DDCVCP.brightness: .supported(
                vcpCode: DDCVCP.brightness,
                reading: DDCReading(current: 30, maximum: 100)
            ),
        ])
        let fresh = MockDDCTransport(results: [
            DDCVCP.brightness: .supported(
                vcpCode: DDCVCP.brightness,
                reading: DDCReading(current: 70, maximum: 100)
            ),
        ])
        var providerCalls = 0
        let service = DisplayHardwareService(
            transportProvider: { _ in
                providerCalls += 1
                return [descriptor.stableID: providerCalls == 1 ? old : fresh]
            },
            interProbeDelay: 0,
            queue: DispatchQueue(label: "test.probe.refresh")
        )

        let first = service.probeSynchronously(descriptor: descriptor)
        #expect(providerCalls == 1)
        #expect(old.isClosed == false)
        #expect(first.brightness == DDCReading(current: 30, maximum: 100))

        let refreshed = service.probeSynchronously(
            descriptor: descriptor,
            refreshTransport: true
        )
        #expect(old.isClosed == true)
        #expect(providerCalls == 2)
        #expect(fresh.isClosed == false)
        #expect(refreshed.brightness == DDCReading(current: 70, maximum: 100))
        #expect(fresh.probedCommands == [0x10, 0x12, 0xD6, 0x60])
    }

    @Test func staleCachedTransportIsRebuiltAndRetriedOnce() {
        let descriptor = makeDescriptor()
        let stale = MockDDCTransport(results: [
            DDCVCP.brightness: .supported(
                vcpCode: DDCVCP.brightness,
                reading: DDCReading(current: 55, maximum: 100)
            ),
            DDCVCP.contrast: .supported(
                vcpCode: DDCVCP.contrast,
                reading: DDCReading(current: 65, maximum: 100)
            ),
            DDCVCP.powerMode: .supported(
                vcpCode: DDCVCP.powerMode,
                reading: DDCReading(current: 1, maximum: 5)
            ),
            DDCVCP.inputSource: .supported(
                vcpCode: DDCVCP.inputSource,
                reading: DDCReading(current: 1, maximum: 10)
            ),
        ])
        let healthy = MockDDCTransport(results: [
            DDCVCP.brightness: .supported(
                vcpCode: DDCVCP.brightness,
                reading: DDCReading(current: 80, maximum: 100)
            ),
            DDCVCP.contrast: .supported(
                vcpCode: DDCVCP.contrast,
                reading: DDCReading(current: 70, maximum: 100)
            ),
            DDCVCP.powerMode: .supported(
                vcpCode: DDCVCP.powerMode,
                reading: DDCReading(current: 1, maximum: 5)
            ),
            DDCVCP.inputSource: .supported(
                vcpCode: DDCVCP.inputSource,
                reading: DDCReading(current: 3, maximum: 10)
            ),
        ])
        var providerCalls = 0
        let service = DisplayHardwareService(
            transportProvider: { _ in
                providerCalls += 1
                return [descriptor.stableID: providerCalls == 1 ? stale : healthy]
            },
            interProbeDelay: 0,
            queue: DispatchQueue(label: "test.probe.retry")
        )

        // First probe caches the working transport.
        let initial = service.probeSynchronously(descriptor: descriptor)
        #expect(providerCalls == 1)
        #expect(initial.brightness == DDCReading(current: 55, maximum: 100))
        #expect(stale.isClosed == false)

        // The cached handle goes stale and every VCP now comes back blocked.
        stale.results = Dictionary(uniqueKeysWithValues: DDCVCP.probeOrder.map { vcp in
            (vcp, DDCFeatureProbeResult.blocked(vcpCode: vcp, detail: "stale handle"))
        })

        let recovered = service.probeSynchronously(descriptor: descriptor)
        #expect(stale.isClosed == true)
        #expect(providerCalls == 2)
        #expect(healthy.isClosed == false)
        #expect(healthy.probedCommands == [0x10, 0x12, 0xD6, 0x60])
        #expect(recovered.brightness == DDCReading(current: 80, maximum: 100))
        #expect(recovered.contrast == DDCReading(current: 70, maximum: 100))
        #expect(recovered.powerModeState == .supported)
        #expect(recovered.inputSourceState == .supported)
        #expect(recovered.powerModeReading == DDCReading(current: 1, maximum: 5))
        #expect(recovered.inputSourceReading == DDCReading(current: 3, maximum: 10))
        #expect(recovered.diagnostics?.results.allSatisfy { $0.state == .supported } == true)
    }

    @Test func allBlockedProbeOnlyRetriesOnce() {
        let descriptor = makeDescriptor()
        let blocked = MockDDCTransport(results: [:])
        var providerCalls = 0
        let service = DisplayHardwareService(
            transportProvider: { _ in
                providerCalls += 1
                return [descriptor.stableID: blocked]
            },
            interProbeDelay: 0,
            queue: DispatchQueue(label: "test.probe.retryOnce")
        )

        let result = service.probeSynchronously(descriptor: descriptor)
        #expect(providerCalls == 2)
        #expect(result.diagnostics?.results.allSatisfy { $0.state == .blocked } == true)
        #expect(blocked.isClosed == true)
        // The provider returned the same instance twice; it must still be closed only once.
        #expect(blocked.closeCount == 1)
    }

    @Test func refreshTransportOnlyClosesAndRebuildsTargetDisplay() {
        let displayA = makeDescriptor(id: 2, stableID: "EXT-A", name: "Monitor A")
        let displayB = makeDescriptor(id: 3, stableID: "EXT-B", name: "Monitor B")
        let transportA1 = MockDDCTransport(results: [
            DDCVCP.brightness: .supported(
                vcpCode: DDCVCP.brightness,
                reading: DDCReading(current: 40, maximum: 100)
            ),
        ])
        let transportA2 = MockDDCTransport(results: [
            DDCVCP.brightness: .supported(
                vcpCode: DDCVCP.brightness,
                reading: DDCReading(current: 75, maximum: 100)
            ),
        ])
        let transportB = MockDDCTransport(results: [
            DDCVCP.brightness: .supported(
                vcpCode: DDCVCP.brightness,
                reading: DDCReading(current: 60, maximum: 100)
            ),
        ])
        var providerCalls = 0
        let service = DisplayHardwareService(
            transportProvider: { _ in
                providerCalls += 1
                if providerCalls == 1 {
                    return [
                        displayA.stableID: transportA1,
                        displayB.stableID: transportB,
                    ]
                }
                return [displayA.stableID: transportA2]
            },
            interProbeDelay: 0,
            queue: DispatchQueue(label: "test.probe.refreshMulti")
        )

        service.updateKnownDisplays([displayA, displayB])
        let firstA = service.probeSynchronously(descriptor: displayA)
        let firstB = service.probeSynchronously(descriptor: displayB)
        #expect(providerCalls == 1)
        #expect(firstA.brightness == DDCReading(current: 40, maximum: 100))
        #expect(firstB.brightness == DDCReading(current: 60, maximum: 100))
        #expect(transportA1.closeCount == 0)
        #expect(transportB.closeCount == 0)

        let refreshedA = service.probeSynchronously(
            descriptor: displayA,
            refreshTransport: true
        )
        #expect(providerCalls == 2)
        #expect(transportA1.isClosed == true)
        #expect(transportA1.closeCount == 1)
        #expect(transportA2.isClosed == false)
        #expect(refreshedA.brightness == DDCReading(current: 75, maximum: 100))
        #expect(transportA2.probedCommands == [0x10, 0x12, 0xD6, 0x60])

        // Display B's cached transport is untouched: still open, same instance, not reprobed.
        #expect(transportB.isClosed == false)
        #expect(transportB.closeCount == 0)
        #expect(transportB.probedCommands == [0x10, 0x12, 0xD6, 0x60])
        let secondB = service.probeSynchronously(descriptor: displayB)
        #expect(providerCalls == 2)
        #expect(secondB.brightness == DDCReading(current: 60, maximum: 100))
        #expect(transportB.isClosed == false)
        #expect(transportB.closeCount == 0)
    }

    @Test func legacyTransportDefaultProbeDistinguishesReadingAndFailure() {
        let legacy = LegacyOnlyTransport()
        legacy.reading = DDCReading(current: 25, maximum: 100)
        let supported = legacy.probeVCP(0x10)
        #expect(supported.state == .supported)
        #expect(supported.reading == DDCReading(current: 25, maximum: 100))

        legacy.reading = nil
        let blocked = legacy.probeVCP(0x10)
        #expect(blocked.state == .blocked)
        #expect(blocked.detail?.isEmpty == false)
    }

    @Test func writeIgnoredDDCFallsBackToSoftwareGammaAndCachesIgnoredState() async {
        let descriptor = makeDescriptor(stableID: "AOC-LOCKED", name: "U2790B")
        // Monitor reports 0x10=20, 0x12=50 as supported and ACKs writes, but never changes values.
        let locked = MockDDCTransport(results: [
            DDCVCP.brightness: .supported(
                vcpCode: DDCVCP.brightness,
                reading: DDCReading(current: 20, maximum: 100)
            ),
            DDCVCP.contrast: .supported(
                vcpCode: DDCVCP.contrast,
                reading: DDCReading(current: 50, maximum: 100)
            ),
        ])
        var gammaApplies: [(brightness: Double, contrast: Double)] = []
        let snapshot = GammaTableSnapshot(red: [0, 1], green: [0, 1], blue: [0, 1])
        let service = DisplayHardwareService(
            gammaCapture: { _ in snapshot },
            gammaApply: { _, b, c, _ in
                gammaApplies.append((b, c))
                return true
            },
            gammaRestore: { _, _ in true },
            transportProvider: { _ in [descriptor.stableID: locked] },
            interProbeDelay: 0,
            ddcWriteVerifyDelay: 0,
            queue: DispatchQueue(label: "test.ddc.writeIgnored")
        )

        let outcome = await withCheckedContinuation { continuation in
            service.apply(
                descriptor: descriptor,
                brightness: 70,
                contrast: 80,
                brightnessTransport: .ddc,
                contrastTransport: .ddc,
                allowSoftwareFallback: true
            ) { outcome in
                continuation.resume(returning: outcome)
            }
        }

        // Retried once per VCP (2 writes each) before declaring write-ignored.
        #expect(locked.writtenValues.filter { $0.command == DDCVCP.brightness }.count == 2)
        #expect(locked.writtenValues.filter { $0.command == DDCVCP.contrast }.count == 2)
        #expect(outcome.brightnessTransport == .software)
        #expect(outcome.contrastTransport == .software)
        #expect(outcome.supportsDDC == false)
        #expect(outcome.error?.contains("忽略 DDC") == true)
        #expect(gammaApplies.count == 1)
        #expect(gammaApplies[0].brightness == 70)
        #expect(gammaApplies[0].contrast == 80)

        // Subsequent apply skips DDC writes immediately once cached as write-ignored.
        let writesBefore = locked.writtenValues.count
        let secondOutcome = await withCheckedContinuation { continuation in
            service.apply(
                descriptor: descriptor,
                brightness: 60,
                contrast: 65,
                brightnessTransport: .ddc,
                contrastTransport: .ddc,
                allowSoftwareFallback: true
            ) { outcome in
                continuation.resume(returning: outcome)
            }
        }
        #expect(locked.writtenValues.count == writesBefore)
        #expect(secondOutcome.brightnessTransport == .software)
        #expect(secondOutcome.contrastTransport == .software)
        #expect(gammaApplies.count == 2)
    }

    @Test func writingSameValueDoesNotFalselyVerifyContrastWhenDraggingBrightnessFirst() async {
        let descriptor = makeDescriptor(stableID: "AOC-CONTRAST-SAME", name: "U2790B")
        let locked = MockDDCTransport(results: [
            DDCVCP.brightness: .supported(
                vcpCode: DDCVCP.brightness,
                reading: DDCReading(current: 20, maximum: 100)
            ),
            DDCVCP.contrast: .supported(
                vcpCode: DDCVCP.contrast,
                reading: DDCReading(current: 50, maximum: 100)
            ),
        ])
        var gammaApplies: [(brightness: Double, contrast: Double)] = []
        let snapshot = GammaTableSnapshot(red: [0, 1], green: [0, 1], blue: [0, 1])
        let service = DisplayHardwareService(
            gammaCapture: { _ in snapshot },
            gammaApply: { _, b, c, _ in
                gammaApplies.append((b, c))
                return true
            },
            gammaRestore: { _, _ in true },
            transportProvider: { _ in [descriptor.stableID: locked] },
            interProbeDelay: 0,
            ddcWriteVerifyDelay: 0,
            queue: DispatchQueue(label: "test.ddc.sameValue")
        )

        // Probe primes last-known values (brightness=20, contrast=50).
        _ = service.probeSynchronously(descriptor: descriptor)

        // Step 1: drag brightness to 80 while contrast stays at 50 (same as hardware).
        let first = await withCheckedContinuation { continuation in
            service.apply(
                descriptor: descriptor,
                brightness: 80,
                contrast: 50,
                brightnessTransport: .ddc,
                contrastTransport: .ddc,
                allowSoftwareFallback: true
            ) { continuation.resume(returning: $0) }
        }
        #expect(first.brightnessTransport == .software)
        #expect(first.contrastTransport == .ddc)

        // Step 2: now drag contrast from 50 to 75 -> must still verify and detect write-ignored!
        let second = await withCheckedContinuation { continuation in
            service.apply(
                descriptor: descriptor,
                brightness: 80,
                contrast: 75,
                brightnessTransport: .software,
                contrastTransport: .ddc,
                allowSoftwareFallback: true
            ) { continuation.resume(returning: $0) }
        }
        #expect(second.brightnessTransport == .software)
        #expect(second.contrastTransport == .software)
        #expect(second.error?.contains("忽略 DDC 对比度写入") == true)
        #expect(gammaApplies.last?.brightness == 80)
        #expect(gammaApplies.last?.contrast == 75)
    }

    @Test func wakePowerOnRefreshesStaleTransportAndRetriesOnce() async {
        let descriptor = makeDescriptor(stableID: "WAKE-RETRY", name: "External")
        let stale = MockDDCTransport(results: [
            DDCVCP.powerMode: .supported(vcpCode: DDCVCP.powerMode, reading: DDCReading(current: 1, maximum: 5)),
        ])
        let fresh = MockDDCTransport(results: [
            DDCVCP.powerMode: .supported(vcpCode: DDCVCP.powerMode, reading: DDCReading(current: 1, maximum: 5)),
        ])
        var providerCalls = 0
        let service = DisplayHardwareService(
            transportProvider: { _ in
                providerCalls += 1
                return [descriptor.stableID: providerCalls == 1 ? stale : fresh]
            },
            interProbeDelay: 0,
            ddcWriteVerifyDelay: 0,
            queue: DispatchQueue(label: "test.ddc.wakeRetry")
        )

        // Prime cache with `stale`.
        _ = service.probeSynchronously(descriptor: descriptor)
        #expect(providerCalls == 1)
        stale.writeSucceeds = false

        let succeeded = await withCheckedContinuation { continuation in
            service.writePowerMode(.on, descriptor: descriptor) { ok in
                continuation.resume(returning: ok)
            }
        }

        #expect(succeeded == true)
        #expect(stale.isClosed == true)
        #expect(providerCalls == 2)
        #expect(fresh.writtenValues.last?.command == DDCVCP.powerMode)
        #expect(fresh.writtenValues.last?.value == DDCPowerMode.on.rawValue)
    }
}

// MARK: - Capability driven UI rules

struct DisplayCapabilityPolicyTests {
    private func diagnostics(
        brightness: DDCFeatureSupportState = .supported,
        contrast: DDCFeatureSupportState = .supported,
        power: DDCFeatureSupportState = .supported,
        input: DDCFeatureSupportState = .supported
    ) -> DisplayDDCDiagnostics {
        func result(_ vcp: UInt8, _ state: DDCFeatureSupportState) -> DDCFeatureProbeResult {
            switch state {
            case .supported:
                return .supported(vcpCode: vcp, reading: DDCReading(current: 50, maximum: 100))
            case .unsupported:
                return .unsupported(vcpCode: vcp)
            case .blocked:
                return .blocked(vcpCode: vcp, detail: "blocked")
            }
        }
        return DisplayDDCDiagnostics(stableID: "EXT-1", results: [
            result(0x10, brightness),
            result(0x12, contrast),
            result(0xD6, power),
            result(0x60, input),
        ])
    }

    @Test func probingExternalDisplayShowsPlaceholderWithoutPretendingSupport() {
        let state = DisplayControlState(
            descriptor: makeDescriptor(),
            brightnessTransport: .unavailable,
            contrastTransport: .unavailable,
            supportsDDC: false,
            isProbing: true
        )
        let caps = state.capabilities
        #expect(caps.isProbingPlaceholder == true)
        #expect(caps.placeholderText == "正在探测 DDC 能力...")
        #expect(caps.showsBrightnessSlider == false)
        #expect(caps.showsContrastSlider == false)
        #expect(caps.showsPowerControls == false)
        #expect(caps.usesGammaBrightnessFallback == false)
        #expect(caps.brightnessLabel == "探测中")
    }

    @Test func externalSupportedFeaturesShowDDCControls() {
        let state = DisplayControlState(
            descriptor: makeDescriptor(),
            brightnessTransport: .ddc,
            contrastTransport: .ddc,
            supportsDDC: true,
            isProbing: false,
            diagnostics: diagnostics()
        )
        let caps = state.capabilities
        #expect(caps.isProbingPlaceholder == false)
        #expect(caps.showsBrightnessSlider == true)
        #expect(caps.showsContrastSlider == true)
        #expect(caps.usesGammaBrightnessFallback == false)
        #expect(caps.brightnessLabel == "DDC")
        #expect(caps.contrastLabel == "DDC")
        #expect(caps.showsPowerControls == true)
        #expect(caps.powerState == .supported)
        #expect(caps.powerUnavailableReason == nil)
    }

    @Test func externalUnsupportedBrightnessWithFallbackUsesGammaAndHidesUnsupportedContrastPower() {
        let state = DisplayControlState(
            descriptor: makeDescriptor(),
            brightnessTransport: .software,
            contrastTransport: .unavailable,
            supportsDDC: false,
            isProbing: false,
            diagnostics: diagnostics(brightness: .unsupported, contrast: .unsupported, power: .unsupported, input: .supported)
        )
        let caps = state.capabilities
        #expect(caps.showsBrightnessSlider == true)
        #expect(caps.usesGammaBrightnessFallback == true)
        #expect(caps.brightnessLabel == "Gamma 兜底")
        #expect(caps.showsContrastSlider == false)
        #expect(caps.contrastLabel == nil)
        #expect(caps.contrastUnavailableReason?.contains("0x12") == true)
        #expect(caps.showsPowerControls == false)
        #expect(caps.powerState == .unsupported)
        #expect(caps.powerUnavailableReason?.contains("0xD6") == true)
        #expect(state.showsContrastSlider == false)
        #expect(state.supportsPowerControl == false)
    }

    @Test func externalBlockedFeaturesFollowSameThreeStateRules() {
        let fallbackState = DisplayControlState(
            descriptor: makeDescriptor(),
            brightnessTransport: .software,
            contrastTransport: .unavailable,
            diagnostics: diagnostics(brightness: .blocked, contrast: .blocked, power: .blocked, input: .blocked)
        )
        #expect(fallbackState.showsBrightnessSlider == true)
        #expect(fallbackState.usesGammaBrightnessFallback == true)
        #expect(fallbackState.showsContrastSlider == false)
        #expect(fallbackState.supportsPowerControl == false)
        #expect(fallbackState.capabilities.powerStateLabel == "blocked")

        let noFallbackState = DisplayControlState(
            descriptor: makeDescriptor(),
            brightnessTransport: .unavailable,
            contrastTransport: .unavailable,
            diagnostics: diagnostics(brightness: .blocked, contrast: .blocked, power: .blocked, input: .blocked)
        )
        #expect(noFallbackState.showsBrightnessSlider == false)
        #expect(noFallbackState.capabilities.brightnessLabel == "不可用")
        #expect(noFallbackState.capabilities.usesGammaBrightnessFallback == false)
    }

    @Test func externalContrastHiddenEvenWhenBrightnessSupportedAndFallbackAllowed() {
        let state = DisplayControlState(
            descriptor: makeDescriptor(),
            brightnessTransport: .ddc,
            contrastTransport: .unavailable,
            diagnostics: diagnostics(brightness: .supported, contrast: .blocked, power: .supported, input: .supported)
        )
        #expect(state.showsBrightnessSlider == true)
        #expect(state.showsContrastSlider == false)
        #expect(state.capabilities.showsPowerControls == true)
    }

    @Test func builtinDisplayKeepsNativeBrightnessAndSoftwareContrastWhenFallbackAllowed() {
        let builtin = makeDescriptor(id: 1, stableID: "BUILTIN", name: "Built-in", isBuiltin: true, isMain: true)
        let state = DisplayControlState(
            descriptor: builtin,
            brightnessTransport: .native,
            contrastTransport: .software,
            isProbing: false
        )
        let caps = state.capabilities
        #expect(caps.isProbingPlaceholder == false)
        #expect(caps.showsBrightnessSlider == true)
        #expect(caps.showsContrastSlider == true)
        #expect(caps.brightnessLabel == "原生")
        #expect(caps.contrastLabel == "软件")
        #expect(caps.powerStateLabel == "内置原生")
        #expect(caps.showsPowerControls == false)

        let noFallback = DisplayControlState(
            descriptor: builtin,
            brightnessTransport: .native,
            contrastTransport: .unavailable
        )
        #expect(noFallback.showsBrightnessSlider == true)
        #expect(noFallback.showsContrastSlider == false)
    }

    @Test func safetyFloorAndResetPolicyRemainIntact() {
        var state = DisplayControlState(
            descriptor: makeDescriptor(),
            brightness: 0,
            contrast: 0,
            brightnessTransport: .software,
            contrastTransport: .unavailable
        )
        #expect(state.brightness == 10)
        #expect(state.contrast == 10)
        state.resetToDefaults()
        #expect(state.brightness == 100)
        #expect(state.contrast == 100)

        let plan = DisplayResetPolicy.plan(for: state)
        #expect(plan.brightness == 100)
        #expect(plan.contrast == 100)
        #expect(plan.restoreSoftwareGamma == true)
        #expect(plan.needsDDCContrastWrite == false)
    }
}

// MARK: - Power state machine fakes

private final class FakePowerScheduler: DisplayPowerScheduler {
    final class ScheduledTask: DisplayPowerCancellable {
        let delay: TimeInterval
        let work: () -> Void
        private(set) var cancelled = false
        private(set) var executed = false

        init(delay: TimeInterval, work: @escaping () -> Void) {
            self.delay = delay
            self.work = work
        }

        func cancel() {
            cancelled = true
        }

        func run() {
            guard !cancelled, !executed else { return }
            executed = true
            work()
        }

        /// Simulates a timer firing even if cancellation raced with dispatch.
        func forceRun() {
            executed = true
            work()
        }
    }

    var scheduled: [ScheduledTask] = []
    var pending: [ScheduledTask] { scheduled.filter { !$0.cancelled && !$0.executed } }

    @discardableResult
    func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> DisplayPowerCancellable {
        let task = ScheduledTask(delay: delay, work: work)
        scheduled.append(task)
        return task
    }

    func runNext() {
        guard let task = pending.first else { return }
        task.run()
    }
}

private final class FakePowerHardware: DisplayPowerHardware {
    var writeLog: [(mode: DDCPowerMode, stableID: String)] = []
    var actionLog: [String] = []
    var powerProbeResult: (DisplayDescriptor) -> DDCFeatureProbeResult = { _ in
        powerResult(0x04)
    }
    var inputProbeResult: DDCFeatureProbeResult = .unsupported(vcpCode: DDCVCP.inputSource)
    var writeSucceeds = true
    var deferPowerProbes = false
    var pendingPowerProbeCompletions: [(DDCFeatureProbeResult) -> Void] = []
    var deferReprobe = false
    var pendingReprobeCompletions: [() -> Void] = []
    var deferRestore = false
    var pendingRestoreCompletions: [() -> Void] = []

    func writePowerMode(_ mode: DDCPowerMode, to display: DisplayDescriptor, completion: @escaping (Bool) -> Void) {
        writeLog.append((mode, display.stableID))
        actionLog.append(String(format: "write:%@:%02X", display.stableID, mode.rawValue))
        completion(writeSucceeds)
    }

    func probePowerMode(of display: DisplayDescriptor, completion: @escaping (DDCFeatureProbeResult) -> Void) {
        actionLog.append("probePower:\(display.stableID)")
        if deferPowerProbes {
            pendingPowerProbeCompletions.append(completion)
        } else {
            completion(powerProbeResult(display))
        }
    }

    func probeInputSource(of display: DisplayDescriptor, completion: @escaping (DDCFeatureProbeResult) -> Void) {
        actionLog.append("probeInput:\(display.stableID)")
        completion(inputProbeResult)
    }

    func reprobeDisplay(_ display: DisplayDescriptor, completion: @escaping () -> Void) {
        actionLog.append("reprobe:\(display.stableID)")
        if deferReprobe {
            pendingReprobeCompletions.append(completion)
        } else {
            completion()
        }
    }

    func restoreDisplayState(_ display: DisplayDescriptor, completion: @escaping () -> Void) {
        actionLog.append("restore:\(display.stableID)")
        if deferRestore {
            pendingRestoreCompletions.append(completion)
        } else {
            completion()
        }
    }
}

private final class ConfigBox {
    var config: DisplayControlConfig
    init(_ config: DisplayControlConfig = DisplayControlConfig(
        sleepPowerOffEnabled: true,
        sleepPowerOffMode: .standby,
        sleepPollingEnabled: true
    )) {
        self.config = config
    }
}

struct DisplayPowerStateMachineTests {
    private func makeMachine(
        hardware: FakePowerHardware,
        scheduler: FakePowerScheduler,
        targets: [DisplayDescriptor],
        configBox: ConfigBox = ConfigBox(),
        maxResendCount: Int = 6,
        pollInterval: TimeInterval = 5,
        wakeSettleDelay: TimeInterval = 0.5,
        eventLogLimit: Int = 50,
        now: @escaping () -> Date = Date.init
    ) -> DisplayPowerStateMachine {
        DisplayPowerStateMachine(
            hardware: hardware,
            scheduler: scheduler,
            targetProvider: { targets },
            configProvider: { configBox.config },
            maxResendCount: maxResendCount,
            pollInterval: pollInterval,
            wakeSettleDelay: wakeSettleDelay,
            eventLogLimit: eventLogLimit,
            now: now
        )
    }

    @Test func sleepSendsStandbyPowerOffAndStartsPolling() {
        let hardware = FakePowerHardware()
        let scheduler = FakePowerScheduler()
        let external = makeDescriptor(stableID: "EXT", name: "Cheap Monitor")
        let builtin = makeDescriptor(id: 1, stableID: "BUILTIN", name: "Built-in", isBuiltin: true)
        let machine = makeMachine(hardware: hardware, scheduler: scheduler, targets: [builtin, external])

        machine.handleScreensDidSleep()

        #expect(machine.state == .sleepVerifyPolling)
        #expect(machine.isPolling == true)
        #expect(machine.poweredOffStableIDs == ["EXT"])
        #expect(hardware.writeLog.count == 1)
        #expect(hardware.writeLog.first?.mode == .standby)
        #expect(hardware.writeLog.first?.stableID == "EXT")
        #expect(scheduler.pending.count == 1)
        #expect(scheduler.pending.first?.delay == 5)
        #expect(machine.events.map(\.action) == [
            "sleepDetected",
            "sleepPowerOff(0x04)",
            "pollingStarted",
        ])
        #expect(machine.events.last?.result.contains("6") == true)

        // Duplicate sleep notifications are ignored.
        machine.handleWillSleep()
        #expect(machine.state == .sleepVerifyPolling)
        #expect(hardware.writeLog.count == 1)
    }

    @Test func sleepPowerOffModeOffSends0x05AndPollingCanBeDisabled() {
        let hardware = FakePowerHardware()
        let scheduler = FakePowerScheduler()
        let configBox = ConfigBox({
            var cfg = DisplayControlConfig()
            cfg.sleepPowerOffEnabled = true
            cfg.sleepPowerOffMode = .off
            cfg.sleepPollingEnabled = false
            return cfg
        }())
        let machine = makeMachine(
            hardware: hardware,
            scheduler: scheduler,
            targets: [makeDescriptor()],
            configBox: configBox
        )

        machine.handleWillSleep()

        #expect(machine.state == .sleeping)
        #expect(machine.isPolling == false)
        #expect(hardware.writeLog.first?.mode == .off)
        #expect(scheduler.pending.isEmpty)
        #expect(machine.poweredOffStableIDs == ["EXT-1"])
    }

    @Test func sleepPowerOffDisabledDoesNothing() {
        let hardware = FakePowerHardware()
        let scheduler = FakePowerScheduler()
        var cfg = DisplayControlConfig()
        cfg.sleepPowerOffEnabled = false
        let machine = makeMachine(
            hardware: hardware,
            scheduler: scheduler,
            targets: [makeDescriptor()],
            configBox: ConfigBox(cfg)
        )

        machine.handleSleep()

        #expect(machine.state == .sleeping)
        #expect(hardware.writeLog.isEmpty)
        #expect(machine.poweredOffDisplays.isEmpty)
        #expect(machine.isPolling == false)
        #expect(scheduler.pending.isEmpty)
        #expect(machine.events.contains { $0.action == "powerOffSkipped" })
    }

    @Test func sleepWriteFailureRemovesDisplayAndDoesNotPoll() {
        let hardware = FakePowerHardware()
        hardware.writeSucceeds = false
        let scheduler = FakePowerScheduler()
        let machine = makeMachine(
            hardware: hardware,
            scheduler: scheduler,
            targets: [makeDescriptor()]
        )

        machine.handleSleep()

        #expect(machine.state == .sleeping)
        #expect(machine.poweredOffDisplays.isEmpty)
        #expect(machine.isPolling == false)
        #expect(scheduler.pending.isEmpty)
        #expect(machine.events.contains { $0.action == "sleepPowerOff(0x04)" && !$0.succeeded })
    }

    @Test func pollingResendsOffWhenDisplayReturnsOnAndStopsAtLimit() {
        let hardware = FakePowerHardware()
        hardware.powerProbeResult = { _ in powerResult(0x01) }
        let scheduler = FakePowerScheduler()
        let machine = makeMachine(
            hardware: hardware,
            scheduler: scheduler,
            targets: [makeDescriptor()],
            maxResendCount: 3
        )

        machine.handleSleep()
        #expect(machine.state == .sleepVerifyPolling)
        #expect(hardware.writeLog.count == 1)

        for expectedCount in 1...3 {
            #expect(scheduler.pending.count == 1)
            scheduler.runNext()
            #expect(machine.resendCount == expectedCount)
            #expect(machine.resendCounts["EXT-1"] == expectedCount)
            // Every resend is a power-off command (0x04).
            #expect(hardware.writeLog.count == 1 + expectedCount)
            #expect(hardware.writeLog.allSatisfy { $0.mode == .standby })
            #expect(hardware.actionLog.filter { $0 == "probeInput:EXT-1" }.count == expectedCount)
        }

        // Limit reached: polling stops, no pending timer, state returns to sleeping.
        #expect(machine.resendCount == 3)
        #expect(machine.isPolling == false)
        #expect(machine.state == .sleeping)
        #expect(scheduler.pending.isEmpty)
        #expect(machine.events.contains { $0.action == "pollingLimitReached" })
        #expect(machine.events.last?.action == "pollingStopped")
    }

    @Test func pollingStopsWhenChannelBecomesBlocked() {
        let hardware = FakePowerHardware()
        hardware.powerProbeResult = { _ in powerResult(nil, state: .blocked, detail: "通道断开") }
        let scheduler = FakePowerScheduler()
        let machine = makeMachine(hardware: hardware, scheduler: scheduler, targets: [makeDescriptor()])

        machine.handleSleep()
        scheduler.runNext()

        #expect(machine.resendCount == 0)
        #expect(machine.isPolling == false)
        #expect(machine.state == .sleeping)
        #expect(scheduler.pending.isEmpty)
        #expect(machine.events.contains { $0.action == "verifyProbe" && !$0.succeeded })
        #expect(machine.events.last?.action == "pollingStopped")
    }

    @Test func pollingStopsWhenPowerModeUnsupported() {
        let hardware = FakePowerHardware()
        hardware.powerProbeResult = { _ in powerResult(nil, state: .unsupported) }
        let scheduler = FakePowerScheduler()
        let machine = makeMachine(hardware: hardware, scheduler: scheduler, targets: [makeDescriptor()])

        machine.handleSleep()
        scheduler.runNext()

        #expect(machine.resendCount == 0)
        #expect(machine.isPolling == false)
        #expect(machine.state == .sleeping)
        #expect(scheduler.pending.isEmpty)
        #expect(machine.events.contains { $0.result.contains("unsupported") })
    }

    @Test func pollingKeepsRunningWhileDisplayStaysOff() {
        let hardware = FakePowerHardware()
        hardware.powerProbeResult = { _ in powerResult(0x04) }
        let scheduler = FakePowerScheduler()
        let machine = makeMachine(hardware: hardware, scheduler: scheduler, targets: [makeDescriptor()])

        machine.handleSleep()
        scheduler.runNext()

        #expect(machine.state == .sleepVerifyPolling)
        #expect(machine.isPolling == true)
        #expect(machine.resendCount == 0)
        #expect(scheduler.pending.count == 1)
        #expect(hardware.writeLog.count == 1)
        #expect(machine.events.contains { $0.action == "verifyProbe" && $0.result.contains("仍为关屏状态") })
    }

    @Test func maxResendZeroStopsOnFirstOnDetection() {
        let hardware = FakePowerHardware()
        hardware.powerProbeResult = { _ in powerResult(0x01) }
        let scheduler = FakePowerScheduler()
        let machine = makeMachine(
            hardware: hardware,
            scheduler: scheduler,
            targets: [makeDescriptor()],
            maxResendCount: 0
        )

        machine.handleSleep()
        scheduler.runNext()

        #expect(machine.resendCount == 0)
        #expect(hardware.writeLog.count == 1)
        #expect(machine.isPolling == false)
        #expect(machine.state == .sleeping)
        #expect(scheduler.pending.isEmpty)
    }

    @Test func wakeStopsPollingThenWakesSettlesReprobesRestoresAndAwakens() {
        let hardware = FakePowerHardware()
        let scheduler = FakePowerScheduler()
        let machine = makeMachine(
            hardware: hardware,
            scheduler: scheduler,
            targets: [makeDescriptor()],
            wakeSettleDelay: 0.5
        )

        machine.handleSleep()
        #expect(machine.state == .sleepVerifyPolling)
        #expect(scheduler.pending.count == 1)
        let pollTask = scheduler.pending[0]
        hardware.actionLog.removeAll()

        machine.handleScreensDidWake()

        // 1) Polling stopped immediately, 2) wake write sent, waiting on settle delay.
        #expect(pollTask.cancelled == true)
        #expect(machine.state == .waking)
        #expect(machine.isPolling == false)
        #expect(hardware.actionLog == ["write:EXT-1:01"])
        #expect(scheduler.pending.count == 1)
        #expect(scheduler.pending.first?.delay == 0.5)
        #expect(machine.events.map(\.action) == [
            "sleepDetected",
            "sleepPowerOff(0x04)",
            "pollingStarted",
            "pollingStopped",
            "wakeDetected",
            "wakePowerOn(0x01)",
        ])

        // 3) settle delay -> 4) reprobe -> 5) restore -> awake.
        scheduler.runNext()
        #expect(hardware.actionLog == [
            "write:EXT-1:01",
            "reprobe:EXT-1",
            "restore:EXT-1",
        ])
        #expect(machine.state == .awake)
        #expect(machine.poweredOffDisplays.isEmpty)
        #expect(machine.resendCounts.isEmpty)
        #expect(machine.events.map(\.action) == [
            "sleepDetected",
            "sleepPowerOff(0x04)",
            "pollingStarted",
            "pollingStopped",
            "wakeDetected",
            "wakePowerOn(0x01)",
            "wakeSettle",
            "reprobeDisplay",
            "restoreDisplayState",
            "awake",
        ])
        #expect(scheduler.pending.isEmpty)

        // Duplicate wake notification after awake is ignored.
        let eventCount = machine.events.count
        machine.handleDidWake()
        #expect(machine.events.count == eventCount)
        #expect(hardware.actionLog.count == 3)
    }

    @Test func wakeInterruptsInFlightPollingAndIgnoresStaleCallback() {
        let hardware = FakePowerHardware()
        hardware.powerProbeResult = { _ in powerResult(0x01) }
        hardware.deferPowerProbes = true
        let scheduler = FakePowerScheduler()
        let machine = makeMachine(
            hardware: hardware,
            scheduler: scheduler,
            targets: [makeDescriptor()],
            wakeSettleDelay: 0.25
        )

        machine.handleSleep()
        scheduler.runNext()
        // A poll probe is now in flight.
        #expect(hardware.pendingPowerProbeCompletions.count == 1)
        #expect(machine.state == .sleepVerifyPolling)
        let staleCompletion = hardware.pendingPowerProbeCompletions[0]

        machine.handleDidWake()
        #expect(machine.state == .waking)
        #expect(machine.isPolling == false)
        hardware.deferPowerProbes = false

        // Stale poll callback arrives after wake started: must be ignored.
        staleCompletion(powerResult(0x01))
        #expect(machine.resendCount == 0)
        #expect(hardware.writeLog.count == 2) // initial 0x04 + wake 0x01, no resend
        #expect(hardware.actionLog.filter { $0.hasPrefix("probeInput") }.isEmpty)

        // Finish wake sequence.
        scheduler.runNext()
        #expect(machine.state == .awake)
        #expect(machine.events.map(\.action).suffix(4) == [
            "wakeSettle",
            "reprobeDisplay",
            "restoreDisplayState",
            "awake",
        ])
    }

    @Test func wakeWithoutPoweredOffDisplaysTransitionsDirectlyToAwake() {
        let hardware = FakePowerHardware()
        let scheduler = FakePowerScheduler()
        var cfg = DisplayControlConfig()
        cfg.sleepPowerOffEnabled = false
        let machine = makeMachine(
            hardware: hardware,
            scheduler: scheduler,
            targets: [makeDescriptor()],
            configBox: ConfigBox(cfg)
        )

        machine.handleSleep()
        #expect(machine.state == .sleeping)
        machine.handleWake()
        #expect(machine.state == .awake)
        #expect(hardware.writeLog.isEmpty)
        #expect(scheduler.pending.isEmpty)
    }

    @Test func wakeWhenAwakeIsIgnored() {
        let hardware = FakePowerHardware()
        let scheduler = FakePowerScheduler()
        let machine = makeMachine(hardware: hardware, scheduler: scheduler, targets: [makeDescriptor()])

        machine.handleWake()
        #expect(machine.state == .awake)
        #expect(machine.events.isEmpty)
        #expect(hardware.actionLog.isEmpty)
    }

    @Test func eventLogIsCappedAndContainsTimestampDisplayActionAndResult() {
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let hardware = FakePowerHardware()
        let scheduler = FakePowerScheduler()
        let machine = makeMachine(
            hardware: hardware,
            scheduler: scheduler,
            targets: [makeDescriptor(stableID: "EXT-1", name: "Cheap Monitor")],
            eventLogLimit: 4,
            now: { fixedDate }
        )

        machine.handleSleep()
        machine.handleWake()
        scheduler.runNext()

        #expect(machine.state == .awake)
        #expect(machine.events.count == 4)
        #expect(machine.events.allSatisfy { $0.timestamp == fixedDate })
        let last = machine.events.last
        #expect(last?.action == "awake")
        #expect(last?.result.isEmpty == false)
        #expect(machine.events.contains { $0.displayName == "Cheap Monitor" && $0.displayStableID == "EXT-1" })
        #expect(machine.events.contains { $0.action == "restoreDisplayState" && $0.displayLabel == "Cheap Monitor" })
    }

    @Test func multiDisplayPollingStopsOnlyExhaustedTargetsThenStopsAll() {
        let hardware = FakePowerHardware()
        hardware.powerProbeResult = { display in
            display.stableID == "EXT-A" ? powerResult(0x01) : powerResult(0x04)
        }
        let scheduler = FakePowerScheduler()
        let targets = [
            makeDescriptor(id: 2, stableID: "EXT-A", name: "A"),
            makeDescriptor(id: 3, stableID: "EXT-B", name: "B"),
        ]
        let machine = makeMachine(
            hardware: hardware,
            scheduler: scheduler,
            targets: targets,
            maxResendCount: 1
        )

        machine.handleSleep()
        #expect(machine.poweredOffStableIDs == ["EXT-A", "EXT-B"])
        scheduler.runNext()

        // EXT-A reached its resend limit, but EXT-B is still polling.
        #expect(machine.isPolling == true)
        #expect(machine.state == .sleepVerifyPolling)
        #expect(machine.resendCounts["EXT-A"] == 1)
        #expect(machine.resendCounts["EXT-B"] == nil)
        #expect(scheduler.pending.count == 1)

        scheduler.runNext()
        #expect(machine.resendCounts["EXT-A"] == 1)
        #expect(machine.isPolling == true)
        #expect(scheduler.pending.count == 1)

        // Wake recovers both previously powered-off displays in order.
        hardware.powerProbeResult = { _ in powerResult(0x04) }
        hardware.actionLog.removeAll()
        machine.handleWake()
        scheduler.runNext()
        #expect(machine.state == .awake)
        #expect(hardware.actionLog.filter { $0.hasPrefix("write:") } == [
            "write:EXT-A:01",
            "write:EXT-B:01",
        ])
        #expect(hardware.actionLog.filter { $0.hasPrefix("reprobe:") } == [
            "reprobe:EXT-A",
            "reprobe:EXT-B",
        ])
        #expect(hardware.actionLog.filter { $0.hasPrefix("restore:") } == [
            "restore:EXT-A",
            "restore:EXT-B",
        ])
    }

    @Test func stopDuringSleepVerifyPollingCancelsTimerAndIgnoresQueuedPoll() {
        let hardware = FakePowerHardware()
        hardware.powerProbeResult = { _ in powerResult(0x01) }
        let scheduler = FakePowerScheduler()
        let machine = makeMachine(
            hardware: hardware,
            scheduler: scheduler,
            targets: [makeDescriptor()],
            maxResendCount: 3
        )

        machine.handleSleep()
        #expect(machine.state == .sleepVerifyPolling)
        #expect(scheduler.pending.count == 1)
        let queuedPoll = scheduler.pending[0]

        machine.stop()

        #expect(machine.state == .awake)
        #expect(machine.isPolling == false)
        #expect(machine.poweredOffDisplays.isEmpty)
        #expect(machine.resendCounts.isEmpty)
        #expect(scheduler.pending.isEmpty)
        #expect(queuedPoll.cancelled == true)

        let actionCountAfterStop = hardware.actionLog.count
        let writeCountAfterStop = hardware.writeLog.count
        // Even if the timer callback races and fires after cancellation, it must be a no-op.
        queuedPoll.forceRun()
        #expect(hardware.actionLog.count == actionCountAfterStop)
        #expect(hardware.writeLog.count == writeCountAfterStop)
        #expect(machine.resendCount == 0)
        #expect(machine.state == .awake)
        #expect(machine.events.last?.action == "stopped")
    }

    @Test func stopDuringSleepVerifyPollingIgnoresInFlightProbeCallback() {
        let hardware = FakePowerHardware()
        hardware.powerProbeResult = { _ in powerResult(0x01) }
        hardware.deferPowerProbes = true
        let scheduler = FakePowerScheduler()
        let machine = makeMachine(
            hardware: hardware,
            scheduler: scheduler,
            targets: [makeDescriptor()],
            maxResendCount: 3
        )

        machine.handleSleep()
        scheduler.runNext()
        #expect(hardware.pendingPowerProbeCompletions.count == 1)
        let staleProbe = hardware.pendingPowerProbeCompletions[0]
        let writesBeforeStop = hardware.writeLog.count
        let actionsBeforeStop = hardware.actionLog.count

        machine.stop()
        #expect(machine.state == .awake)
        #expect(machine.isPolling == false)
        #expect(scheduler.pending.isEmpty)

        staleProbe(powerResult(0x01))

        #expect(machine.resendCount == 0)
        #expect(hardware.writeLog.count == writesBeforeStop)
        #expect(hardware.actionLog.count == actionsBeforeStop)
        #expect(machine.state == .awake)
    }

    @Test func stopDuringWakingSettleDelayCancelsTimerAndPreventsReprobeOrRestore() {
        let hardware = FakePowerHardware()
        let scheduler = FakePowerScheduler()
        let machine = makeMachine(
            hardware: hardware,
            scheduler: scheduler,
            targets: [makeDescriptor()],
            wakeSettleDelay: 0.5
        )

        machine.handleSleep()
        machine.handleWake()
        #expect(machine.state == .waking)
        #expect(scheduler.pending.count == 1)
        let settleTimer = scheduler.pending[0]
        #expect(settleTimer.delay == 0.5)

        machine.stop()

        #expect(machine.state == .awake)
        #expect(machine.poweredOffDisplays.isEmpty)
        #expect(machine.isPolling == false)
        #expect(scheduler.pending.isEmpty)
        #expect(settleTimer.cancelled == true)

        let actionsAfterStop = hardware.actionLog
        let writesAfterStop = hardware.writeLog.count
        // Delayed callback firing late must not reprobe or restore anything.
        settleTimer.forceRun()
        #expect(hardware.actionLog == actionsAfterStop)
        #expect(hardware.writeLog.count == writesAfterStop)
        #expect(hardware.actionLog.filter { $0.hasPrefix("reprobe:") }.isEmpty)
        #expect(hardware.actionLog.filter { $0.hasPrefix("restore:") }.isEmpty)
        #expect(machine.state == .awake)
    }

    @Test func stopMidAsyncRecoveryChainIgnoresInFlightReprobeAndRestoreCallbacks() {
        let hardware = FakePowerHardware()
        hardware.deferReprobe = true
        hardware.deferRestore = true
        let scheduler = FakePowerScheduler()
        let machine = makeMachine(
            hardware: hardware,
            scheduler: scheduler,
            targets: [makeDescriptor()],
            wakeSettleDelay: 0.25
        )

        machine.handleSleep()
        machine.handleWake()
        scheduler.runNext()
        // Settle elapsed, reprobe is in flight and awaiting its async completion.
        #expect(machine.state == .waking)
        #expect(hardware.pendingReprobeCompletions.count == 1)
        #expect(hardware.actionLog.filter { $0.hasPrefix("reprobe:") }.count == 1)
        #expect(hardware.actionLog.filter { $0.hasPrefix("restore:") }.isEmpty)

        machine.stop()
        #expect(machine.state == .awake)
        #expect(machine.poweredOffDisplays.isEmpty)
        #expect(scheduler.pending.isEmpty)

        let actionsAfterStop = hardware.actionLog
        let writesAfterStop = hardware.writeLog.count

        // In-flight reprobe completion arrives after stop: must not advance to restore.
        hardware.pendingReprobeCompletions[0]()
        #expect(hardware.actionLog == actionsAfterStop)
        #expect(hardware.writeLog.count == writesAfterStop)
        #expect(hardware.pendingRestoreCompletions.isEmpty)
        #expect(machine.state == .awake)
        #expect(machine.events.last?.action == "stopped")
    }

    @Test func stopIsIdempotentAndResetsCleanly() {
        let hardware = FakePowerHardware()
        let scheduler = FakePowerScheduler()
        let machine = makeMachine(hardware: hardware, scheduler: scheduler, targets: [makeDescriptor()])

        machine.stop()
        machine.stop()

        #expect(machine.state == .awake)
        #expect(machine.poweredOffDisplays.isEmpty)
        #expect(machine.resendCounts.isEmpty)
        #expect(machine.isPolling == false)
        #expect(scheduler.pending.isEmpty)
        #expect(hardware.actionLog.isEmpty)
    }
}

// MARK: - OSD & cable troubleshooting advisor

struct DisplayTroubleshootingAdvisorTests {
    private func diagnostics(
        brightness: DDCFeatureSupportState = .supported,
        contrast: DDCFeatureSupportState = .supported,
        power: DDCFeatureSupportState = .supported,
        input: DDCFeatureSupportState = .supported,
        isBuiltin: Bool = false
    ) -> DisplayDDCDiagnostics {
        func result(_ vcp: UInt8, _ state: DDCFeatureSupportState) -> DDCFeatureProbeResult {
            switch state {
            case .supported:
                return .supported(vcpCode: vcp, reading: DDCReading(current: 1, maximum: 5))
            case .unsupported:
                return .unsupported(vcpCode: vcp)
            case .blocked:
                return .blocked(vcpCode: vcp, detail: "blocked")
            }
        }
        return DisplayDDCDiagnostics(
            stableID: "EXT",
            displayName: "Monitor",
            isBuiltin: isBuiltin,
            results: [
                result(0x10, brightness),
                result(0x12, contrast),
                result(0xD6, power),
                result(0x60, input),
            ]
        )
    }

    private func highlightedTopics(_ items: [DisplayTroubleshootingItem]) -> Set<DisplayTroubleshootingTopic> {
        Set(items.filter(\.isHighlighted).map(\.topic))
    }

    @Test func blockedFeatureHighlightsOSDAndCableAdvice() {
        let items = DisplayTroubleshootingAdvisor.recommendations(
            for: [diagnostics(brightness: .blocked, power: .supported)]
        )
        #expect(items.count == DisplayTroubleshootingTopic.allCases.count)
        let highlighted = highlightedTopics(items)
        #expect(highlighted == [.osdDDCCI, .directCable, .avoidAdapters, .appleSiliconHDMI])
        #expect(highlighted.contains(.autoSource) == false)
        #expect(highlighted.contains(.dpDeepSleep) == false)
    }

    @Test func powerUnsupportedHighlightsAutoSourceAndDeepSleepGuidance() {
        let items = DisplayTroubleshootingAdvisor.recommendations(
            for: [diagnostics(power: .unsupported)]
        )
        let highlighted = highlightedTopics(items)
        #expect(highlighted == [.autoSource, .dpDeepSleep, .macDeepSleep])
        let deepSleep = items.first { $0.topic == .macDeepSleep }
        #expect(deepSleep?.detail.contains("冻结") == true)
    }

    @Test func observedNoInputIssueHighlightsPowerGuidanceEvenWithoutDiagnostics() {
        let items = DisplayTroubleshootingAdvisor.recommendations(
            for: [],
            sleepPowerIssueObserved: true
        )
        #expect(highlightedTopics(items) == [.autoSource, .dpDeepSleep, .macDeepSleep])
    }

    @Test func cleanSupportedDiagnosticsHighlightNothing() {
        let items = DisplayTroubleshootingAdvisor.recommendations(
            for: [diagnostics(), diagnostics(brightness: .blocked, power: .blocked, isBuiltin: true)]
        )
        #expect(highlightedTopics(items).isEmpty)
    }
}
