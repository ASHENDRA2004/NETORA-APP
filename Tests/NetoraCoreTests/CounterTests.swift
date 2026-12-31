import Foundation
import Testing
@testable import NetoraCore

// MOCK DATA NOTICE: all values in this file are synthetic test fixtures.

@Suite("Counter math")
struct CounterMathTests {
    @Test func normalIncrease() {
        #expect(CounterDelta.between(previous: 1_000, current: 1_500) == .normal(500))
        #expect(CounterDelta.between(previous: 7, current: 7) == .normal(0))
    }

    @Test func overflow32Bit() {
        let prev = UInt64(UInt32.max) - 99   // 100 bytes before wrapping
        let d = CounterDelta.between(previous: prev, current: 50, width: .bits32)
        #expect(d == .wrapped(150))
    }

    @Test func overflow64Bit() {
        let d = CounterDelta.between(previous: UInt64.max - 9, current: 5, width: .bits64)
        #expect(d == .wrapped(15))
    }

    @Test func resetIsNotMistakenForWrap() {
        // Counter at 5 GB drops to 2 KB: interface was reset; count only the 2 KB since reset.
        #expect(CounterDelta.between(previous: 5_000_000_000, current: 2_048) == .reset(2_048))
        #expect(CounterDelta.between(previous: 1_000_000, current: 10, width: .bits32) == .reset(10))
    }

    @Test func plausibilityGuard() {
        let g = PlausibilityGuard(maxBytesPerSecond: 1_000)
        #expect(g.accepts(900, elapsed: 1))
        #expect(!g.accepts(5_000, elapsed: 2))
        #expect(g.accepts(1_000, elapsed: 0.1)) // minimum 1 s window
    }
}

@Suite("Interface accounting")
struct InterfaceAccountingTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func snap(_ name: String, _ rx: UInt64, _ tx: UInt64, index: UInt32 = 1) -> InterfaceSnapshot {
        InterfaceSnapshot(name: name, index: index, rxBytes: rx, txBytes: tx)
    }

    @Test func classification() {
        #expect(InterfaceClassifier.role(forBSDName: "en0") == .physical)
        #expect(InterfaceClassifier.role(forBSDName: "utun3") == .tunnel)
        #expect(InterfaceClassifier.role(forBSDName: "lo0") == .loopback)
        #expect(InterfaceClassifier.role(forBSDName: "awdl0") == .peerToPeer)
        #expect(InterfaceClassifier.role(forBSDName: "bridge0") == .virtual)
        #expect(InterfaceClassifier.role(forBSDName: "anpi0") == .virtual)
    }

    @Test func firstSampleIsBaselineOnly() {
        let a = InterfaceAccountant()
        #expect(a.ingest([snap("en0", 9_000_000, 1_000_000)], at: t0) == nil)
        let r = a.ingest([snap("en0", 9_000_500, 1_000_100)], at: t0 + 1)!
        #expect(r.countedRx == 500)
        #expect(r.countedTx == 100)
    }

    @Test func downloadAndUploadTotalsAcrossInterfaces() {
        let a = InterfaceAccountant()
        _ = a.ingest([snap("en0", 0, 0), snap("en7", 100, 100, index: 7)], at: t0)
        let r = a.ingest([snap("en0", 1_000, 200), snap("en7", 600, 150, index: 7)], at: t0 + 2)!
        #expect(r.countedRx == 1_500)
        #expect(r.countedTx == 250)
    }

    @Test func vpnTunnelIsNotDoubleCounted() {
        let a = InterfaceAccountant()
        _ = a.ingest([snap("en0", 0, 0), snap("utun4", 0, 0, index: 20), snap("lo0", 0, 0, index: 9)], at: t0)
        // 1 MB browsed through the VPN: appears on utun4 (plaintext) and on en0 (encrypted, slightly larger).
        let r = a.ingest([snap("en0", 1_060_000, 60_000), snap("utun4", 1_000_000, 50_000, index: 20),
                          snap("lo0", 5_000_000, 5_000_000, index: 9)], at: t0 + 1)!
        #expect(r.countedRx == 1_060_000)
        #expect(r.countedTx == 60_000)
        #expect(r.tunnelRx == 1_000_000)
    }

    @Test func counterResetCountsOnlyNewTraffic() {
        let a = InterfaceAccountant()
        _ = a.ingest([snap("en0", 50_000_000, 1_000)], at: t0)
        let r = a.ingest([snap("en0", 3_000, 10)], at: t0 + 1)!
        #expect(r.countedRx == 3_000)
        #expect(r.interfaces.first?.counterEvent == .reset)
    }

    @Test func recreatedInterfaceWithNewIndex() {
        let a = InterfaceAccountant()
        _ = a.ingest([snap("en5", 9_999, 9_999, index: 5)], at: t0)
        // USB tether unplugged and replugged: same name, new kernel index, counters restart.
        let r = a.ingest([snap("en5", 400, 40, index: 12)], at: t0 + 1)!
        #expect(r.countedRx == 400)
        #expect(r.interfaces.first?.counterEvent == .newInterface)
    }

    @Test func implausibleJumpIsRejected() {
        let a = InterfaceAccountant(plausibility: PlausibilityGuard(maxBytesPerSecond: 1_000_000))
        _ = a.ingest([snap("en0", 0, 0)], at: t0)
        let r = a.ingest([snap("en0", 900_000_000, 0)], at: t0 + 1)!
        #expect(r.countedRx == 0)
        #expect(r.rejected == ["en0"])
    }

    @Test func gapsAreFlaggedDiscontinuous() {
        let a = InterfaceAccountant(gapThreshold: 30)
        _ = a.ingest([snap("en0", 0, 0)], at: t0)
        #expect(a.ingest([snap("en0", 10, 0)], at: t0 + 2)!.isDiscontinuous == false)
        #expect(a.ingest([snap("en0", 20, 0)], at: t0 + 600)!.isDiscontinuous == true)
    }

    @Test func sleepWakeMarksNextSampleOnly() {
        let a = InterfaceAccountant()
        _ = a.ingest([snap("en0", 0, 0)], at: t0)
        a.markDiscontinuity()
        let woke = a.ingest([snap("en0", 5_000, 0)], at: t0 + 3)!
        #expect(woke.isDiscontinuous)
        #expect(woke.countedRx == 5_000) // real OS-counted traffic (e.g. Power Nap) is kept, flagged approximate
        #expect(a.ingest([snap("en0", 6_000, 0)], at: t0 + 5)!.isDiscontinuous == false)
    }

    @Test func resumeWithinSameBootRecoversCounterDelta() {
        let first = InterfaceAccountant()
        _ = first.ingest([snap("en0", 1_000, 100)], at: t0)
        let cps = first.checkpoints(bootTime: 42, at: t0)

        let second = InterfaceAccountant()
        #expect(second.resume(from: cps, currentBootTime: 42))
        let r = second.ingest([snap("en0", 4_000, 400)], at: t0 + 120)!
        #expect(r.countedRx == 3_000)
        #expect(r.isDiscontinuous)
    }

    @Test func resumeAfterRebootIsRefused() {
        let cps = [CounterCheckpoint(name: "en0", index: 1, rxBytes: 9_000, txBytes: 0, bootTime: 1, savedAt: t0)]
        let a = InterfaceAccountant()
        #expect(a.resume(from: cps, currentBootTime: 2) == false)
        #expect(a.ingest([snap("en0", 100, 0)], at: t0 + 10) == nil) // baseline, nothing claimed
    }

    @Test func realKernelCountersAreReadable() throws {
        // Reads this Mac's real counters (no mock): there is always at least a loopback interface.
        let list = try InterfaceReader.read()
        #expect(list.contains { $0.name.hasPrefix("lo") })
        #expect(InterfaceReader.bootTime() > 0)
    }
}

@Suite("Units")
struct UnitTests {
    @Test func decimal() {
        #expect(ByteFormatter.string(UInt64(999)) == "999 B")
        #expect(ByteFormatter.string(UInt64(1_000)) == "1.00 KB")
        #expect(ByteFormatter.string(UInt64(4_820_000_000)) == "4.82 GB")
        #expect(ByteFormatter.string(UInt64(1_500_000_000_000)) == "1.50 TB")
        #expect(ByteFormatter.rate(2_400_000) == "2.40 MB/s")
        #expect(ByteFormatter.rate(120_000) == "120 KB/s")
    }

    @Test func binary() {
        #expect(ByteFormatter.string(UInt64(1_024), style: .binary) == "1.00 KiB")
        #expect(ByteFormatter.string(UInt64(1_073_741_824), style: .binary) == "1.00 GiB")
        #expect(ByteFormatter.string(UInt64(1_000_000), style: .binary) == "977 KiB")
    }

    @Test func parsing() {
        #expect(ByteFormatter.parse("100 GB") == 100_000_000_000)
        #expect(ByteFormatter.parse("1.5tb") == 1_500_000_000_000)
        #expect(ByteFormatter.parse("2 GiB") == 2_147_483_648)
        #expect(ByteFormatter.parse("abc") == nil)
        #expect(ByteFormatter.parse("10 XB") == nil)
    }
}
