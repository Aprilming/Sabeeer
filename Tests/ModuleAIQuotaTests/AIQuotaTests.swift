import Foundation
import Testing
@testable import ModuleAIQuota

struct AIQuotaTests {
    @Test func testProcessRunnerDrainsLargeStdoutWithoutDeadlock() async {
        // Produce >128KB output (well above the 64KB macOS pipe buffer)
        let res = await AIQuotaProcessRunner.run(
            executablePath: "/bin/sh",
            arguments: ["-c", "python3 -c 'print(\"A\" * 150000)'"],
            timeout: 5.0
        )
        #expect(!res.timedOut)
        #expect(res.launchError == nil)
        #expect(res.terminationStatus == 0)
        #expect(res.stdout.count >= 150000)
    }

    @Test func testProcessRunnerEnforcesTimeoutAndKillsProcess() async {
        let start = Date()
        let res = await AIQuotaProcessRunner.run(
            executablePath: "/bin/sleep",
            arguments: ["10"],
            timeout: 0.4
        )
        let elapsed = Date().timeIntervalSince(start)
        #expect(res.timedOut)
        #expect(elapsed < 3.0)
    }

    @Test func testProcessRunnerCancelsSubprocessWhenTaskCancelled() async {
        let start = Date()
        let task = Task {
            await AIQuotaProcessRunner.run(
                executablePath: "/bin/sleep",
                arguments: ["10"],
                timeout: 10.0
            )
        }
        try? await Task.sleep(nanoseconds: 150_000_000)
        task.cancel()
        _ = await task.value
        let elapsed = Date().timeIntervalSince(start)
        #expect(elapsed < 3.0)
    }

    @Test func testJSScriptParserHandlesCompactMultiGroupAndErrors() throws {
        let compact = AIQuotaJSScriptRunner.parseScriptResultJSON(
            #"{"label":"DeepSeek","remainingPercent":82,"weeklyPercent":60,"resetAt":"2026-12-24T12:00:00Z","subtitle":"余额 ¥42.5"}"#,
            defaultLabel: "Fallback"
        )
        let compactSnap = try compact.get()
        #expect(compactSnap.groups.count == 1)
        #expect(compactSnap.groups[0].name == "DeepSeek")
        #expect(compactSnap.groups[0].fiveHourPercent == 82)
        #expect(compactSnap.groups[0].weeklyPercent == 60)
        #expect(compactSnap.subtitle == "余额 ¥42.5")

        let multi = AIQuotaJSScriptRunner.parseScriptResultJSON(
            #"{"groups":[{"name":"Same","fiveHourPercent":70},{"name":"Same","fiveHourPercent":40}]}"#,
            defaultLabel: "Fallback"
        )
        let multiSnap = try multi.get()
        #expect(multiSnap.groups.count == 2)
        // Duplicate names must still produce unique Identifiable IDs
        #expect(multiSnap.groups[0].id != multiSnap.groups[1].id)

        let numeric = AIQuotaJSScriptRunner.parseScriptResultJSON("75", defaultLabel: "MyAI")
        let numericSnap = try numeric.get()
        #expect(numericSnap.groups[0].fiveHourPercent == 75)

        let invalid = AIQuotaJSScriptRunner.parseScriptResultJSON("not json", defaultLabel: "X")
        if case .success = invalid {
            Issue.record("Expected failure for invalid JSON")
        }
    }

    @Test func testCodexWhamUsageJSONParsing() throws {
        let json = """
        {
          "plan_type": "plus",
          "rate_limit": {
            "primary_window": {
              "used_percent": 22,
              "limit_window_seconds": 18000,
              "reset_at": 1798024800
            },
            "secondary_window": {
              "used_percent": 45,
              "limit_window_seconds": 604800,
              "reset_at": 1798629600
            }
          }
        }
        """
        let parsed = AIQuotaCodexFetcher.parseWhamUsageJSON(Data(json.utf8))
        let snap = try #require(parsed).get()
        #expect(snap.groups.count == 1)
        #expect(snap.groups[0].name == "ChatGPT (Plus)")
        #expect(snap.groups[0].fiveHourPercent == 78)
        #expect(snap.groups[0].weeklyPercent == 55)
        #expect(snap.groups[0].fiveHourResetTime != nil)
        #expect(snap.groups[0].weeklyResetTime != nil)
    }

    @Test func testNonCLIAgyAppPathDetection() {
        #expect(AIQuotaCLILocator.looksLikeNonCLIAgyBinary(atPath: "/Applications/Antigravity.app/Contents/Resources/app/bin/agy"))
        #expect(!AIQuotaCLILocator.looksLikeNonCLIAgyBinary(atPath: "/Users/someone/.local/bin/agy"))
    }
}
