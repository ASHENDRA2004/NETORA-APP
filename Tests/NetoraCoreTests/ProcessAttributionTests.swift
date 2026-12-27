import Foundation
import Testing
@testable import NetoraCore

// MOCK DATA NOTICE: synthetic nettop output and process tables.

@Suite("Process attribution")
struct ProcessAttributionTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func parsesNettopCSV() {
        let output = """
        ,bytes_in,bytes_out,
        apsd.381,288419,38678,
        Microsoft Edge .2240,9788061,3865250,
        com.apple.WebKi.9123,10,20,
        garbage line
        """
        let rows = NettopParser.parse(output)
        #expect(rows.count == 3)
        #expect(rows[0] == ProcessCounter(name: "apsd", pid: 381, rxBytes: 288_419, txBytes: 38_678))
        #expect(rows[1].name == "Microsoft Edge")
        #expect(rows[2].name == "com.apple.WebKi")
        #expect(rows[2].pid == 9123)
    }

    @Test func baselinesExistingProcesses() {
        let acc = ProcessAccountant()
        let start: (Int32) -> UInt64? = { _ in UInt64(self.t0.timeIntervalSince1970) - 3_600 }
        #expect(acc.ingest([ProcessCounter(name: "Safari", pid: 10, rxBytes: 5_000, txBytes: 100)], at: t0, startTimeOf: start).isEmpty)
        let d = acc.ingest([ProcessCounter(name: "Safari", pid: 10, rxBytes: 7_000, txBytes: 150)], at: t0 + 2, startTimeOf: start)
        #expect(d == [ProcessDelta(pid: 10, name: "Safari", rxBytes: 2_000, txBytes: 50)])
    }

    @Test func newProcessCountsFully() {
        let acc = ProcessAccountant()
        _ = acc.ingest([], at: t0, startTimeOf: { _ in nil })
        let d = acc.ingest([ProcessCounter(name: "curl", pid: 77, rxBytes: 1_234, txBytes: 56)], at: t0 + 2,
                           startTimeOf: { _ in UInt64(self.t0.timeIntervalSince1970) + 1 })
        #expect(d.first?.rxBytes == 1_234)
    }

    @Test func pidReuseIsDetectedByStartTime() {
        let acc = ProcessAccountant()
        let old = UInt64(t0.timeIntervalSince1970) - 100
        _ = acc.ingest([ProcessCounter(name: "a", pid: 500, rxBytes: 90_000, txBytes: 0)], at: t0, startTimeOf: { _ in old })
        // PID 500 now belongs to a different, newer process with smaller counters.
        let fresh = UInt64(t0.timeIntervalSince1970) + 1
        let d = acc.ingest([ProcessCounter(name: "b", pid: 500, rxBytes: 300, txBytes: 0)], at: t0 + 2, startTimeOf: { _ in fresh })
        #expect(d == [ProcessDelta(pid: 500, name: "b", rxBytes: 300, txBytes: 0)])
    }

    @Test func terminatedProcessDoesNotProduceNegativeDelta() {
        let acc = ProcessAccountant()
        let s: (Int32) -> UInt64? = { _ in 1 }
        _ = acc.ingest([ProcessCounter(name: "x", pid: 1, rxBytes: 100, txBytes: 0)], at: t0, startTimeOf: s)
        #expect(acc.ingest([], at: t0 + 1, startTimeOf: s).isEmpty)
    }

    @Test func groupsHelpersUnderParentApp() {
        let helper = AppIdentity.resolve(
            executablePath: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper",
            processName: "Google Chrome H")
        let main = AppIdentity.resolve(executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", processName: "Google Chrome")
        #expect(helper.id == main.id)
        #expect(helper.displayName == "Google Chrome")
        #expect(!helper.isSystem)
    }

    @Test func systemDaemonsAndFallbacks() {
        let d = AppIdentity.resolve(executablePath: "/usr/libexec/nsurlsessiond", processName: "nsurlsessiond")
        #expect(d.isSystem)
        #expect(d.displayName == "Background Downloads (nsurlsessiond)")
        let su = AppIdentity.resolve(executablePath: "/System/Library/CoreServices/Software Update.app/Contents/MacOS/x", processName: "x")
        #expect(su.isSystem && su.displayName == "Software Update")
        let gone = AppIdentity.resolve(executablePath: nil, processName: "shortlived")
        #expect(gone.id == "name:shortlived")
        #expect(gone.displayName == "shortlived")
    }

    @Test func friendlyNamesForMacOSServices() {
        #expect(AppIdentity.resolve(executablePath: "/usr/libexec/apsd", processName: "apsd").displayName == "Push Notifications (apsd)")
        #expect(AppIdentity.resolve(executablePath: nil, processName: "rapportd").displayName == "Continuity & Handoff (rapportd)")
        // Unknown tools and real apps keep their own names.
        #expect(AppIdentity.resolve(executablePath: "/opt/homebrew/bin/curl", processName: "curl").displayName == "curl")
        #expect(AppIdentity.resolve(executablePath: "/Applications/WhatsApp.app/Contents/MacOS/WhatsApp", processName: "WhatsApp").displayName == "WhatsApp")
        // Rows stored before names existed get them when read back.
        let stored = AppIdentity(id: "proc:/usr/libexec/helpd", displayName: "helpd", bundlePath: nil, isSystem: true)
        #expect(stored.withFriendlyName().displayName == "macOS Help (helpd)")
    }
}
