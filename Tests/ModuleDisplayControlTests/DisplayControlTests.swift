import CoreGraphics
import Foundation
import MacSaberShared
import ModuleDisplayControl
import Testing

struct DisplayControlConfigTests {
    @Test func defaultsAreBackwardCompatible() throws {
        let config = DisplayControlConfig()
        #expect(config.enabled == true)
        #expect(config.showInMenuBar == true)
        #expect(config.allowSoftwareFallback == true)
        #expect(config.profiles.isEmpty)

        let decoded = try JSONDecoder().decode(DisplayControlConfig.self, from: Data("{}".utf8))
        #expect(decoded == config)
    }

    @Test func legacyAppConfigWithoutDisplayControlUsesDefaults() throws {
        var appConfig = AppConfig()
        appConfig.displayControl.enabled = false
        appConfig.displayControl.showInMenuBar = false
        appConfig.displayControl.profiles["DISPLAY-1"] = DisplayProfile(brightness: 70, contrast: 60)

        let data = try JSONEncoder().encode(appConfig)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "displayControl")
        let legacyData = try JSONSerialization.data(withJSONObject: json)

        let decoded = try JSONDecoder().decode(AppConfig.self, from: legacyData)
        #expect(decoded.displayControl == DisplayControlConfig())
        #expect(decoded.displayControl.enabled == true)
        #expect(decoded.displayControl.profiles.isEmpty)
    }

    @Test func partialLegacyDisplayControlJSONFillsMissingFields() throws {
        let json = """
        { "enabled": false }
        """
        let decoded = try JSONDecoder().decode(DisplayControlConfig.self, from: Data(json.utf8))
        #expect(decoded.enabled == false)
        #expect(decoded.showInMenuBar == true)
        #expect(decoded.allowSoftwareFallback == true)
        #expect(decoded.profiles.isEmpty)
    }

    @Test func profilesRoundTripAndPreserveFallbackOverride() throws {
        var config = DisplayControlConfig(
            enabled: true,
            showInMenuBar: false,
            allowSoftwareFallback: true
        )
        config.profiles["BUILTIN"] = DisplayProfile(brightness: 65, contrast: 80)
        config.profiles["EXTERNAL"] = DisplayProfile(brightness: 40, contrast: 55, allowSoftwareFallback: false)

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(DisplayControlConfig.self, from: data)

        #expect(decoded == config)
        #expect(decoded.showInMenuBar == false)
        #expect(decoded.profiles["BUILTIN"]?.brightness == 65)
        #expect(decoded.profiles["BUILTIN"]?.allowSoftwareFallback == nil)
        #expect(decoded.profiles["EXTERNAL"]?.allowSoftwareFallback == false)
        #expect(decoded.effectiveAllowSoftwareFallback(for: "BUILTIN") == true)
        #expect(decoded.effectiveAllowSoftwareFallback(for: "EXTERNAL") == false)
        #expect(decoded.effectiveAllowSoftwareFallback(for: "UNKNOWN") == true)
    }

    @Test func profileClampsOutOfRangeValuesOnInitAndDecode() throws {
        let profile = DisplayProfile(brightness: 180, contrast: -20)
        #expect(profile.brightness == 100)
        #expect(profile.contrast == 0)

        let json = """
        { "brightness": -8, "contrast": 130 }
        """
        let decoded = try JSONDecoder().decode(DisplayProfile.self, from: Data(json.utf8))
        #expect(decoded.brightness == 0)
        #expect(decoded.contrast == 100)
    }
}

struct DisplayControlStateTests {
    private func descriptor(
        id: CGDirectDisplayID,
        stableID: String,
        name: String,
        isBuiltin: Bool,
        isMain: Bool = false
    ) -> DisplayDescriptor {
        DisplayDescriptor(
            displayID: id,
            stableID: stableID,
            name: name,
            isBuiltin: isBuiltin,
            isMain: isMain
        )
    }

    @Test func stableIdentifierUsesSerialOrFallsBackToDisplayID() {
        let withSerial = DisplayDiscovery.stableIdentifier(vendor: 0x10AC, model: 0xA1B2, serial: 0x12345678, displayID: 1)
        #expect(withSerial == "10AC-A1B2-12345678")

        let withoutSerial = DisplayDiscovery.stableIdentifier(vendor: 0x0610, model: 0x0001, serial: 0, displayID: 7)
        #expect(withoutSerial == "0610-0001-id7")
    }

    @Test func builtinAndExternalStatesStayIndependent() {
        let builtinDescriptor = descriptor(id: 1, stableID: "BUILTIN", name: "Built-in Retina Display", isBuiltin: true, isMain: true)
        let externalDescriptor = descriptor(id: 2, stableID: "EXTERNAL", name: "DELL U2720Q", isBuiltin: false)

        var builtinState = DisplayControlState(
            descriptor: builtinDescriptor,
            brightness: 80,
            contrast: 100,
            brightnessTransport: .native,
            contrastTransport: .software
        )
        var externalState = DisplayControlState(
            descriptor: externalDescriptor,
            brightness: 60,
            contrast: 70,
            brightnessTransport: .ddc,
            contrastTransport: .ddc,
            supportsDDC: true
        )

        builtinState.setBrightness(45)
        externalState.setContrast(30)

        #expect(builtinState.brightness == 45)
        #expect(builtinState.contrast == 100)
        #expect(externalState.brightness == 60)
        #expect(externalState.contrast == 30)
        #expect(builtinState.descriptor.locationLabel == "内置")
        #expect(externalState.descriptor.locationLabel == "外置")
        #expect(builtinState.brightnessTransport == .native)
        #expect(externalState.contrastTransport == .ddc)
        #expect(builtinState.id != externalState.id)
        #expect(builtinState.stableID != externalState.stableID)
    }

    @Test func stateClampsPercentagesAndResetsToDefaults() {
        var state = DisplayControlState(
            descriptor: descriptor(id: 1, stableID: "D1", name: "Display", isBuiltin: false),
            brightness: 150,
            contrast: -30
        )
        #expect(state.brightness == 100)
        #expect(state.contrast == 10)
        #expect(state.contrastPercentText == "10%")

        state.setBrightness(42.4)
        state.setContrast(88.6)
        #expect(state.brightnessPercentText == "42%")
        #expect(state.contrastPercentText == "89%")

        state.resetToDefaults()
        #expect(state.brightness == 100)
        #expect(state.contrast == 100)
    }

    @Test func brightnessAndContrastHaveTenPercentSafetyFloor() {
        #expect(DisplayControlState.minimumBrightnessPercent == 10)
        #expect(DisplayControlState.minimumContrastPercent == 10)

        var state = DisplayControlState(
            descriptor: descriptor(id: 1, stableID: "FLOOR", name: "Display", isBuiltin: false),
            brightness: 0,
            contrast: 0
        )
        #expect(state.brightness == 10)
        #expect(state.contrast == 10)

        state.setBrightness(-50)
        state.setContrast(-1)
        #expect(state.brightness == 10)
        #expect(state.contrast == 10)

        state.setBrightness(9.9)
        state.setContrast(9.9)
        #expect(state.brightness == 10)
        #expect(state.contrast == 10)

        // Static write-path clamps used by DisplayHardwareService (native + DDC VCP 0x10/0x12).
        #expect(DisplayControlState.clampBrightness(0) == 10)
        #expect(DisplayControlState.clampBrightness(9.9) == 10)
        #expect(DisplayControlState.clampBrightness(55) == 55)
        #expect(DisplayControlState.clampBrightness(200) == 100)
        #expect(DisplayControlState.clampContrast(0) == 10)
        #expect(DisplayControlState.clampContrast(9.9) == 10)
        #expect(DisplayControlState.clampContrast(55) == 55)
        #expect(DisplayControlState.clampContrast(200) == 100)
    }

    @Test func resetPolicyPreservesHardwareValuesAndResetsOnlySoftwareDimensions() {
        let mixed = DisplayControlState(
            descriptor: descriptor(id: 1, stableID: "MIXED", name: "Display", isBuiltin: true),
            brightness: 72,
            contrast: 64,
            brightnessTransport: .native,
            contrastTransport: .software
        )
        let mixedPlan = DisplayResetPolicy.plan(for: mixed)
        #expect(mixedPlan.brightness == 72)
        #expect(mixedPlan.contrast == 100)
        #expect(mixedPlan.restoreSoftwareGamma == true)
        #expect(mixedPlan.needsNativeBrightnessReadBack == true)
        #expect(mixedPlan.needsDDCBrightnessReadBack == false)
        #expect(mixedPlan.needsDDCContrastReadBack == false)

        let ddc = DisplayControlState(
            descriptor: descriptor(id: 2, stableID: "DDC", name: "External", isBuiltin: false),
            brightness: 55,
            contrast: 45,
            brightnessTransport: .ddc,
            contrastTransport: .ddc,
            supportsDDC: true
        )
        let ddcPlan = DisplayResetPolicy.plan(for: ddc)
        #expect(ddcPlan.brightness == 55)
        #expect(ddcPlan.contrast == 45)
        #expect(ddcPlan.restoreSoftwareGamma == false)
        #expect(ddcPlan.needsNativeBrightnessReadBack == false)
        #expect(ddcPlan.needsDDCBrightnessReadBack == true)
        #expect(ddcPlan.needsDDCContrastReadBack == true)

        let software = DisplayControlState(
            descriptor: descriptor(id: 3, stableID: "SOFT", name: "External", isBuiltin: false),
            brightness: 40,
            contrast: 60,
            brightnessTransport: .software,
            contrastTransport: .software
        )
        let softwarePlan = DisplayResetPolicy.plan(for: software)
        #expect(softwarePlan.brightness == 100)
        #expect(softwarePlan.contrast == 100)
        #expect(softwarePlan.restoreSoftwareGamma == true)
        #expect(softwarePlan.needsNativeBrightnessReadBack == false)
        #expect(softwarePlan.needsDDCBrightnessReadBack == false)
        #expect(softwarePlan.needsDDCContrastReadBack == false)

        let mixedExternal = DisplayControlState(
            descriptor: descriptor(id: 4, stableID: "MIXED2", name: "External", isBuiltin: false),
            brightness: 33,
            contrast: 66,
            brightnessTransport: .software,
            contrastTransport: .ddc
        )
        let mixedExternalPlan = DisplayResetPolicy.plan(for: mixedExternal)
        #expect(mixedExternalPlan.brightness == 100)
        #expect(mixedExternalPlan.contrast == 66)
        #expect(mixedExternalPlan.restoreSoftwareGamma == true)
        #expect(mixedExternalPlan.needsDDCBrightnessReadBack == false)
        #expect(mixedExternalPlan.needsDDCContrastReadBack == true)
    }
}

struct GammaCompositorTests {
    @Test func neutralTableIsLinearIdentity() {
        let table = GammaCompositor.linearTable(size: 256)
        #expect(table.count == 256)
        #expect(table.first == 0)
        #expect(table.last == 65535)
        for index in 0..<256 {
            let expected = UInt16((Double(index) / 255.0 * 65535.0).rounded())
            #expect(table[index] == expected)
        }
    }

    @Test func brightnessScalesOutputLinearly() {
        let full = GammaCompositor.makeTable(size: 101, brightnessPercent: 100, contrastPercent: 100)
        let half = GammaCompositor.makeTable(size: 101, brightnessPercent: 50, contrastPercent: 100)

        #expect(half.first == 0)
        #expect(half.last == UInt16((0.5 * 65535.0).rounded()))
        for index in 0..<101 {
            let expected = UInt16((Double(full[index]) * 0.5).rounded())
            #expect(abs(Int(half[index]) - Int(expected)) <= 1)
        }
    }

    @Test func contrastCompressesAroundMidpoint() {
        let table = GammaCompositor.makeTable(size: 101, brightnessPercent: 100, contrastPercent: 50)
        // 0.5 contrast maps 0 -> 0.25, 0.5 -> 0.5, 1 -> 0.75.
        #expect(abs(Int(table[0]) - Int((0.25 * 65535.0).rounded())) <= 1)
        #expect(abs(Int(table[50]) - Int((0.5 * 65535.0).rounded())) <= 1)
        #expect(abs(Int(table[100]) - Int((0.75 * 65535.0).rounded())) <= 1)

        for index in 1..<table.count {
            #expect(table[index] >= table[index - 1])
        }
    }

    @Test func brightnessAndContrastAreComposedInSingleTable() {
        let brightness: Double = 80
        let contrast: Double = 60
        let table = GammaCompositor.makeTable(size: 256, brightnessPercent: brightness, contrastPercent: contrast)
        let brightnessOnly = GammaCompositor.makeTable(size: 256, brightnessPercent: brightness, contrastPercent: 100)
        let contrastOnly = GammaCompositor.makeTable(size: 256, brightnessPercent: 100, contrastPercent: contrast)

        #expect(table != brightnessOnly)
        #expect(table != contrastOnly)

        for index in 0..<256 {
            let input = Double(index) / 255.0
            let expected = min(max(((input - 0.5) * (contrast / 100.0) + 0.5) * (brightness / 100.0), 0), 1)
            let expectedValue = UInt16((expected * 65535.0).rounded())
            #expect(abs(Int(table[index]) - Int(expectedValue)) <= 1)
        }

        for index in 1..<table.count {
            #expect(table[index] >= table[index - 1])
        }
    }

    @Test func outOfRangeValuesAreClamped() {
        let clampedLow = GammaCompositor.makeTable(size: 33, brightnessPercent: -50, contrastPercent: -10)
        let zero = GammaCompositor.makeTable(size: 33, brightnessPercent: 0, contrastPercent: 0)
        let floor = GammaCompositor.makeTable(size: 33, brightnessPercent: 10, contrastPercent: 10)
        #expect(clampedLow == zero)
        #expect(zero == floor)

        // Both brightness and contrast are clamped to their safety floors, so the table is
        // neither pure black nor flat mid-gray.
        let expectedFirst = UInt16((0.425 * GammaCompositor.minimumBrightnessFactor * 65535.0).rounded())
        let expectedLast = UInt16((0.575 * GammaCompositor.minimumBrightnessFactor * 65535.0).rounded())
        #expect(zero.first == expectedFirst)
        #expect(zero.last == expectedLast)
        #expect(zero.first! > 0)
        #expect(zero.last! > zero.first!)

        let clampedHigh = GammaCompositor.makeTable(size: 33, brightnessPercent: 400, contrastPercent: 300)
        let full = GammaCompositor.makeTable(size: 33, brightnessPercent: 100, contrastPercent: 100)
        #expect(clampedHigh == full)
    }

    @Test func softwareBrightnessHasSafetyFloorToAvoidBlackScreen() {
        #expect(GammaCompositor.minimumBrightnessFactor == 0.15)
        #expect(GammaCompositor.brightnessFactor(for: 0) == 0.15)
        #expect(GammaCompositor.brightnessFactor(for: 10) == 0.15)
        #expect(GammaCompositor.brightnessFactor(for: 15) == 0.15)
        #expect(GammaCompositor.brightnessFactor(for: 50) == 0.5)
        #expect(GammaCompositor.brightnessFactor(for: 100) == 1.0)

        let zeroBrightness = GammaCompositor.makeTable(size: 256, brightnessPercent: 0, contrastPercent: 100)
        #expect(zeroBrightness.last == UInt16((0.15 * 65535.0).rounded()))
        #expect(zeroBrightness.last! > 0)
    }

    @Test func softwareContrastHasSafetyFloorToAvoidFlatGrayScreen() {
        #expect(GammaCompositor.minimumContrastFactor == 0.15)
        #expect(GammaCompositor.contrastFactor(for: 0) == 0.15)
        #expect(GammaCompositor.contrastFactor(for: 10) == 0.15)
        #expect(GammaCompositor.contrastFactor(for: 15) == 0.15)
        #expect(GammaCompositor.contrastFactor(for: 50) == 0.5)
        #expect(GammaCompositor.contrastFactor(for: 100) == 1.0)

        let zeroContrast = GammaCompositor.makeTable(size: 256, brightnessPercent: 100, contrastPercent: 0)
        #expect(zeroContrast.first == UInt16((0.425 * 65535.0).rounded()))
        #expect(zeroContrast.last == UInt16((0.575 * 65535.0).rounded()))
        #expect(zeroContrast.last! > zeroContrast.first!)
    }

    @Test func neutralDetectionAndCalibrationTrackerPreserveFirstOriginal() {
        #expect(GammaCompositor.isNeutral(brightnessPercent: 100, contrastPercent: 100))
        #expect(!GammaCompositor.isNeutral(brightnessPercent: 99, contrastPercent: 100))
        #expect(!GammaCompositor.isNeutral(brightnessPercent: 100, contrastPercent: 99))

        let original = GammaTableSnapshot(
            red: [0.1, 0.5, 0.9],
            green: [0.2, 0.4, 0.8],
            blue: [0.3, 0.6, 0.7]
        )
        let later = GammaTableSnapshot(
            red: [0, 0.5, 1],
            green: [0, 0.5, 1],
            blue: [0, 0.5, 1]
        )
        var tracker = GammaCalibrationTracker()
        #expect(tracker.modifiedDisplayIDs.isEmpty)
        tracker.recordIfNeeded(original, for: 1)
        tracker.recordIfNeeded(later, for: 1)
        #expect(tracker.original(for: 1) == original)
        #expect(tracker.original(for: 2) == nil)
        #expect(tracker.modifiedDisplayIDs == [1])
        #expect(tracker.takeOriginal(for: 2) == nil)
        #expect(tracker.takeOriginal(for: 1) == original)
        #expect(tracker.modifiedDisplayIDs.isEmpty)
    }

    @Test func gammaSnapshotValidatesChannelsBeforeRestore() {
        let valid = GammaTableSnapshot(red: [0, 1], green: [0, 1], blue: [0, 1])
        #expect(valid.isValid)
        #expect(valid.sampleCount == 2)

        let mismatched = GammaTableSnapshot(red: [0, 1], green: [0], blue: [0, 1])
        #expect(!mismatched.isValid)
        let tooShort = GammaTableSnapshot(red: [1], green: [1], blue: [1])
        #expect(!tooShort.isValid)
        #expect(GammaCompositor.restore(displayID: 0, snapshot: mismatched) == false)
        #expect(GammaCompositor.restore(displayID: 0, snapshot: tooShort) == false)
    }
}

struct DDCWireTests {
    @Test func standardPacketsHaveValidChecksums() {
        let write = DDCWire.standardWritePacket(command: DDCVCP.brightness, value: 0x0064)
        #expect(write.count == 7)
        #expect(write[0] == 0x51)
        #expect(write[1] == 0x84)
        #expect(write[2] == 0x03)
        #expect(write[3] == 0x10)
        #expect(write[4] == 0x00)
        #expect(write[5] == 0x64)
        #expect(write[6] == DDCWire.checksum(seed: 0x6E, bytes: write[0..<6]))

        let read = DDCWire.standardReadPacket(command: DDCVCP.brightness)
        #expect(read == [0x51, 0x82, 0x01, 0x10, 0xAC])
    }

    @Test func appleSiliconPacketsHaveValidChecksums() {
        let read = DDCWire.appleSiliconReadPacket(command: DDCVCP.brightness)
        #expect(read.count == 4)
        #expect(read[0] == 0x82)
        #expect(read[1] == 0x01)
        #expect(read[2] == 0x10)
        #expect(read[3] == DDCWire.checksum(seed: 0x6E, bytes: read[0..<3]))

        let write = DDCWire.appleSiliconWritePacket(command: DDCVCP.contrast, value: 0x0032)
        #expect(write.count == 6)
        #expect(write[0] == 0x84)
        #expect(write[1] == 0x03)
        #expect(write[2] == 0x12)
        #expect(write[3] == 0x00)
        #expect(write[4] == 0x32)
        #expect(write[5] == DDCWire.checksum(seed: 0x3F, bytes: write[0..<5]))
    }

    @Test func parsesValidReplyAndRejectsCorruptReplies() {
        var reply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x32, 0x00]
        reply[10] = DDCWire.checksum(seed: 0x50, bytes: reply[0..<10])

        let parsed = DDCWire.parseReply(reply, command: DDCVCP.brightness)
        #expect(parsed == DDCReading(current: 50, maximum: 100))
        #expect(parsed?.percent == 50)

        var badChecksum = reply
        badChecksum[10] ^= 0xFF
        #expect(DDCWire.parseReply(badChecksum, command: DDCVCP.brightness) == nil)

        #expect(DDCWire.parseReply(reply, command: DDCVCP.contrast) == nil)
        #expect(DDCWire.parseReply(Array(reply.prefix(5)), command: DDCVCP.brightness) == nil)
    }
}

struct DDCMatchingPolicyTests {
    private func display(
        id: CGDirectDisplayID,
        stableID: String,
        name: String,
        vendor: UInt32 = 0,
        model: UInt32 = 0,
        serial: UInt32 = 0,
        isBuiltin: Bool = false
    ) -> DisplayDescriptor {
        DisplayDescriptor(
            displayID: id,
            stableID: stableID,
            name: name,
            isBuiltin: isBuiltin,
            isMain: false,
            vendorNumber: vendor,
            modelNumber: model,
            serialNumber: serial
        )
    }

    @Test func singleExternalAndSingleCandidateAllowsUniqueFallback() {
        let external = display(id: 2, stableID: "EXT", name: "Monitor")
        let match = DDCMatchingPolicy.match(
            displays: [external],
            candidates: [DDCServiceCandidate()]
        )
        #expect(match == ["EXT": 0])
    }

    @Test func multipleExternalDisplaysWithoutEvidenceNeverPairByOrder() {
        let first = display(id: 2, stableID: "EXT1", name: "Monitor A")
        let second = display(id: 3, stableID: "EXT2", name: "Monitor B")
        let candidates = [DDCServiceCandidate(), DDCServiceCandidate()]

        #expect(DDCMatchingPolicy.match(displays: [first, second], candidates: candidates).isEmpty)
        #expect(DDCMatchingPolicy.match(displays: [first], candidates: candidates).isEmpty)
        #expect(DDCMatchingPolicy.match(displays: [first, second], candidates: [DDCServiceCandidate()]).isEmpty)
    }

    @Test func matchesBySerialAndEDIDAndVendorProduct() {
        let dell = display(
            id: 2,
            stableID: "EXT1",
            name: "DELL U2720Q",
            vendor: 0x10AC,
            model: 0x1234,
            serial: 0x1111_1111
        )
        let lg = display(
            id: 3,
            stableID: "EXT2",
            name: "LG UltraFine",
            vendor: 0x1E6D,
            model: 0xABCD,
            serial: 0x2222_2222
        )
        let candidateLG = DDCServiceCandidate(productName: "Other", serialNumber: 0x2222_2222)
        let candidateDell = DDCServiceCandidate(productName: "DELL U2720Q", serialNumber: 0x1111_1111)
        let match = DDCMatchingPolicy.match(
            displays: [dell, lg],
            candidates: [candidateLG, candidateDell]
        )
        #expect(match["EXT1"] == 1)
        #expect(match["EXT2"] == 0)

        #expect(DDCMatchingPolicy.decodePNPVendorID("DEL") == 0x10AC)
        #expect(DDCMatchingPolicy.decodePNPVendorID("GSM") == 0x1E6D)
        #expect(DDCMatchingPolicy.decodePNPVendorID("??") == nil)

        let byEDIDDisplay = display(
            id: 4,
            stableID: "EDID",
            name: "Unknown Name",
            vendor: 0x10AC,
            model: 0x3412
        )
        // EDID product bytes are little-endian: model 0x3412 -> "1234".
        let byEDID = DDCServiceCandidate(edidUUID: "10AC-1234-0101-0000")
        #expect(DDCMatchingPolicy.matchScore(display: byEDIDDisplay, candidate: byEDID) == 4)
        #expect(DDCMatchingPolicy.match(displays: [byEDIDDisplay], candidates: [byEDID]) == ["EDID": 0])

        let byVendorProductDisplay = display(
            id: 5,
            stableID: "PNP",
            name: "DELL U2720Q",
            vendor: 0x10AC,
            model: 0x9999
        )
        let byVendorProduct = DDCServiceCandidate(productName: "DELL U2720Q", manufacturerID: "DEL")
        #expect(DDCMatchingPolicy.matchScore(display: byVendorProductDisplay, candidate: byVendorProduct) == 5)
        #expect(DDCMatchingPolicy.match(displays: [byVendorProductDisplay], candidates: [byVendorProduct]) == ["PNP": 0])
    }

    @Test func ambiguousEvidenceLeavesDisplayForSoftwareFallback() {
        let external = display(
            id: 2,
            stableID: "EXT",
            name: "DELL U2720Q",
            vendor: 0x10AC,
            model: 0x1234
        )
        let candidates = [
            DDCServiceCandidate(productName: "DELL U2720Q", manufacturerID: "DEL"),
            DDCServiceCandidate(productName: "DELL U2720Q", manufacturerID: "DEL"),
        ]
        #expect(DDCMatchingPolicy.match(displays: [external], candidates: candidates).isEmpty)
    }
}
