import CoreGraphics
import Dispatch
import Foundation
import MacSaberCore
import MacSaberShared
@testable import ModuleDisplayControl
import Testing

@Suite(.serialized)
@MainActor
struct DisplayResetRaceTests {
    private func descriptor(
        id: CGDirectDisplayID,
        stableID: String,
        isBuiltin: Bool
    ) -> DisplayDescriptor {
        DisplayDescriptor(
            displayID: id,
            stableID: stableID,
            name: isBuiltin ? "Built-in Retina Display" : "DELL U2720Q",
            isBuiltin: isBuiltin,
            isMain: isBuiltin
        )
    }

    private func withTemporaryProfile(
        for stableID: String,
        profile: DisplayProfile? = nil,
        _ body: () async -> Void
    ) async {
        let original = ConfigStore.shared.config.displayControl.profiles[stableID]
        if let profile {
            ConfigStore.shared.config.displayControl.profiles[stableID] = profile
        }
        defer {
            if let original {
                ConfigStore.shared.config.displayControl.profiles[stableID] = original
            } else {
                ConfigStore.shared.config.displayControl.profiles.removeValue(forKey: stableID)
            }
        }
        await body()
    }

    @Test func consecutiveResetsIgnoreStaleFailureCallback() async {
        let lock = NSLock()
        var nativeCalls = 0
        let firstStarted = DispatchSemaphore(value: 0)
        let releaseFirst = DispatchSemaphore(value: 0)
        let secondStarted = DispatchSemaphore(value: 0)
        let releaseSecond = DispatchSemaphore(value: 0)
        defer {
            releaseFirst.signal()
            releaseSecond.signal()
        }

        let service = DisplayHardwareService(
            nativeSetBrightness: { _, _ in
                lock.lock()
                nativeCalls += 1
                let call = nativeCalls
                lock.unlock()
                if call == 1 {
                    firstStarted.signal()
                    releaseFirst.wait()
                    return false
                }
                secondStarted.signal()
                releaseSecond.wait()
                return true
            },
            gammaCapture: { _ in nil },
            gammaApply: { _, _, _, _ in false },
            gammaRestore: { _, _ in true },
            ddcTransportProvider: nil
        )
        let display = descriptor(id: 201, stableID: "RACE-CONSECUTIVE", isBuiltin: true)
        let state = DisplayControlState(
            descriptor: display,
            brightness: 70,
            contrast: 100,
            brightnessTransport: .native,
            contrastTransport: .unavailable
        )
        let controller = DisplayControlController(hardware: service, displays: [state])

        await withTemporaryProfile(for: "RACE-CONSECUTIVE") {
            controller.resetDisplay(201)
            #expect(firstStarted.wait(timeout: .now() + 2) == .success)

            controller.resetDisplay(201)
            releaseFirst.signal()
            #expect(secondStarted.wait(timeout: .now() + 2) == .success)

            // The stale first reset failed, but its callback must not surface an error.
            try? await Task.sleep(nanoseconds: 50_000_000)
            #expect(controller.lastError == nil)
            #expect(controller.displays.first?.lastError == nil)
            #expect(controller.displays.first?.brightness == 50)

            releaseSecond.signal()
            try? await Task.sleep(nanoseconds: 100_000_000)
            #expect(controller.lastError == nil)
            #expect(controller.displays.first?.lastError == nil)
            #expect(controller.displays.first?.brightness == 50)
        }
    }

    @Test func adjustmentAfterResetIgnoresStaleResetError() async {
        let applyStarted = DispatchSemaphore(value: 0)
        let releaseApply = DispatchSemaphore(value: 0)
        defer { releaseApply.signal() }

        let service = DisplayHardwareService(
            nativeSetBrightness: { _, value in
                if abs(value - 0.5) < 0.001 {
                    return false
                }
                applyStarted.signal()
                releaseApply.wait()
                return true
            },
            gammaCapture: { _ in nil },
            gammaApply: { _, _, _, _ in false },
            gammaRestore: { _, _ in true },
            ddcTransportProvider: nil
        )
        let display = descriptor(id: 202, stableID: "RACE-ADJUST", isBuiltin: true)
        let state = DisplayControlState(
            descriptor: display,
            brightness: 70,
            contrast: 100,
            brightnessTransport: .native,
            contrastTransport: .software
        )
        let controller = DisplayControlController(hardware: service, displays: [state])

        await withTemporaryProfile(
            for: "RACE-ADJUST",
            profile: DisplayProfile(brightness: 70, contrast: 100, allowSoftwareFallback: true)
        ) {
            controller.resetDisplay(202)
            controller.setBrightness(80, for: 202)

            #expect(controller.displays.first?.brightness == 80)
            #expect(controller.displays.first?.contrast == 100)

            #expect(applyStarted.wait(timeout: .now() + 2) == .success)
            // Let the stale reset failure callback run while the new apply is still pending.
            try? await Task.sleep(nanoseconds: 50_000_000)
            #expect(controller.lastError == nil)
            #expect(controller.displays.first?.lastError == nil)

            releaseApply.signal()
            try? await Task.sleep(nanoseconds: 100_000_000)
            #expect(controller.lastError == nil)
            #expect(controller.displays.first?.lastError == nil)
            #expect(controller.displays.first?.brightness == 80)
        }
    }

    @Test func removedDisplayIgnoresStaleResetCallback() async {
        let resetStarted = DispatchSemaphore(value: 0)
        let releaseReset = DispatchSemaphore(value: 0)
        defer { releaseReset.signal() }

        let service = DisplayHardwareService(
            nativeSetBrightness: { _, _ in
                resetStarted.signal()
                releaseReset.wait()
                return false
            },
            gammaCapture: { _ in nil },
            gammaApply: { _, _, _, _ in false },
            gammaRestore: { _, _ in true },
            ddcTransportProvider: nil
        )
        let display = descriptor(id: 203, stableID: "RACE-REMOVED", isBuiltin: true)
        let state = DisplayControlState(
            descriptor: display,
            brightness: 70,
            contrast: 100,
            brightnessTransport: .native,
            contrastTransport: .unavailable
        )
        let controller = DisplayControlController(hardware: service, displays: [state])

        await withTemporaryProfile(for: "RACE-REMOVED") {
            controller.resetDisplay(203)
            #expect(resetStarted.wait(timeout: .now() + 2) == .success)

            controller.rescan(with: [])
            #expect(controller.displays.isEmpty)

            releaseReset.signal()
            try? await Task.sleep(nanoseconds: 100_000_000)
            #expect(controller.displays.isEmpty)
            #expect(controller.lastError == nil)
        }
    }

    @Test func oldApplyOutcomeDoesNotOverwriteResetStateOrError() async {
        let lock = NSLock()
        var gammaApplyCalls = 0
        let applyStarted = DispatchSemaphore(value: 0)
        let releaseApply = DispatchSemaphore(value: 0)
        defer { releaseApply.signal() }
        let snapshot = GammaTableSnapshot(red: [0, 1], green: [0, 1], blue: [0, 1])

        let service = DisplayHardwareService(
            nativeSetBrightness: { _, _ in true },
            gammaCapture: { _ in snapshot },
            gammaApply: { _, _, _, _ in
                lock.lock()
                gammaApplyCalls += 1
                lock.unlock()
                applyStarted.signal()
                releaseApply.wait()
                return false
            },
            gammaRestore: { _, _ in true },
            ddcTransportProvider: nil
        )
        let display = descriptor(id: 204, stableID: "RACE-APPLY", isBuiltin: false)
        let state = DisplayControlState(
            descriptor: display,
            brightness: 40,
            contrast: 60,
            brightnessTransport: .software,
            contrastTransport: .software
        )
        let controller = DisplayControlController(hardware: service, displays: [state])

        await withTemporaryProfile(
            for: "RACE-APPLY",
            profile: DisplayProfile(brightness: 40, contrast: 60, allowSoftwareFallback: true)
        ) {
            controller.setBrightness(70, for: 204)
            #expect(applyStarted.wait(timeout: .now() + 2) == .success)

            // Reset while the old apply is already executing on the hardware queue.
            controller.resetDisplay(204)
            #expect(controller.displays.first?.brightness == 100)
            #expect(controller.displays.first?.contrast == 100)

            releaseApply.signal()
            try? await Task.sleep(nanoseconds: 100_000_000)

            #expect(controller.lastError == nil)
            #expect(controller.displays.first?.lastError == nil)
            #expect(controller.displays.first?.brightness == 100)
            #expect(controller.displays.first?.contrast == 100)
            #expect(gammaApplyCalls == 1)
        }
    }
}
