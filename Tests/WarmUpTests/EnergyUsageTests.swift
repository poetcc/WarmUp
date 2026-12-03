import Foundation
import XCTest
@testable import WarmUp

final class EnergyUsageTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private let power = Watts(value: 60, source: "system")

    func testInterpolatesAcrossMinuteBoundary() {
        var meter = EnergyUsageAccumulator()
        meter.record(Watts(value: 30, source: "system"), uptime: 10, date: base.addingTimeInterval(58))
        meter.record(Watts(value: 90, source: "system", estimated: true), uptime: 14, date: base.addingTimeInterval(62))
        let first = meter.minutes[EnergyUsageAccumulator.minute(for: base)]
        let second = meter.minutes[EnergyUsageAccumulator.minute(for: base) + 1]
        XCTAssertEqual(first, EnergyUsageTotal(wattSeconds: 90, seconds: 2, estimatedSeconds: 2))
        XCTAssertEqual(second, EnergyUsageTotal(wattSeconds: 150, seconds: 2, estimatedSeconds: 2))
    }

    func testGapsSourceChangesAndClockRewindDoNotAddEnergy() {
        var meter = EnergyUsageAccumulator()
        func append(_ watts: Watts?, _ uptime: Double, _ offset: Double) {
            meter.record(watts, uptime: uptime, date: base.addingTimeInterval(offset))
        }
        append(power, 0, 0)
        append(nil, 1, 1)
        append(power, 2, 2)
        append(power, 20, 20)
        append(Watts(value: 60, source: "changed"), 21, 21)
        append(power, 22, 22)
        meter.interrupt()
        append(power, 23, 23)
        append(power, 24, 2)
        append(power, 25, 3)
        XCTAssertTrue(meter.minutes.isEmpty)
        append(power, 30, 30)
        append(power, 32, 32)
        XCTAssertEqual(meter.minutes.values.first?.wattSeconds, 120)
    }

    func testBatchedHistoryIncludesUnsavedMinuteAndSurvivesReopen() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("energy.sqlite")
        let range = DateInterval(start: base, duration: 60)
        let store = EnergyUsageStore(url: url)
        store.record(power, uptime: 1, date: base)
        store.record(power, uptime: 6, date: base.addingTimeInterval(5))
        var reading = await store.snapshot(range: range, bins: [range])
        XCTAssertEqual(reading.total.wattSeconds, 300)
        XCTAssertEqual(reading.total.seconds, 5)
        store.finish()
        store.record(power, uptime: 11, date: base.addingTimeInterval(10))
        reading = await store.snapshot(range: range, bins: [range])
        XCTAssertEqual(reading.total.wattSeconds, 600)
        store.finish()
        let reopened = EnergyUsageStore(url: url)
        reopened.record(power, uptime: 12, date: base.addingTimeInterval(11))
        reopened.record(power, uptime: 16, date: base.addingTimeInterval(15))
        let restored = await reopened.snapshot(range: range, bins: [range])
        XCTAssertTrue(restored.storageAvailable)
        XCTAssertEqual(restored.total.wattSeconds, 600)
        XCTAssertEqual(restored.bins, [restored.total])
    }

    func testMinuteAndHourPagesMeetWithoutOverlap() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let interval = DateInterval(start: base, duration: 26 * 3600 + 32)
        for unit in [EnergyUsageUnit.minute, .hour] {
            let current = EnergyUsagePage(range: interval, unit: unit, earlierPages: 0, calendar: calendar)
            let earlier = EnergyUsagePage(range: interval, unit: unit, earlierPages: 1, calendar: calendar)
            XCTAssertEqual(current.intervals.count, unit.pageSize)
            XCTAssertTrue(current.hasEarlier)
            XCTAssertEqual(current.intervals.first?.start, earlier.intervals.last?.end)
            XCTAssertEqual(current.intervals.last?.end, interval.end)
        }
    }

    func testHybridSplitUsesActualInputAndCountsSystemTotalOnce() {
        let energy = Energy(adapter: Watts(value: 88, source: "input"),
                            system: Watts(value: 100, source: "system"),
                            pack: Watts(value: -10, source: "battery", estimated: true),
                            connected: true, rated: 140)
        let hybrid = EnergyUsageContext(energy: energy, adapterConnected: nil, lowPower: false)
        XCTAssertEqual(hybrid.tag.supply, .hybrid)
        XCTAssertEqual(hybrid.batteryShare ?? 0, 10 / 98, accuracy: 0.0001)
        var meter = EnergyUsageAccumulator()
        meter.record(energy.system, uptime: 1, date: base, context: hybrid)
        meter.record(energy.system, uptime: 6, date: base.addingTimeInterval(5), context: hybrid)
        let key = EnergyUsageAccumulator.minute(for: base)
        XCTAssertEqual(meter.minutes[key]?.wattSeconds, 500)
        let attributed = meter.breakdowns[key]?.verifiedHybrid
        XCTAssertEqual(attributed?.splitWattSeconds, 500)
        XCTAssertEqual(attributed?.batteryWattSeconds ?? 0, 500 * 10 / 98, accuracy: 0.01)

        var unreliable = energy
        unreliable.adapter = nil
        let unsplit = EnergyUsageContext(energy: unreliable, adapterConnected: true, lowPower: false)
        XCTAssertEqual(unsplit.tag.supply, .hybrid)
        XCTAssertNil(unsplit.batteryShare)
        meter.record(unreliable.system, uptime: 11, date: base.addingTimeInterval(10), context: unsplit)
        XCTAssertEqual(meter.breakdowns[key]?.verifiedHybrid.wattSeconds, 1000)
        XCTAssertEqual(meter.breakdowns[key]?.verifiedHybrid.splitWattSeconds, 500)
    }

    func testSupplyAndLowPowerPersistIndependently() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("energy.sqlite")
        let range = DateInterval(start: base, duration: 60)
        let store = EnergyUsageStore(url: url)
        store.record(power, uptime: 0, date: base)
        store.record(power, uptime: 5, date: base.addingTimeInterval(5))
        store.finish()

        let unplugged = EnergyUsageContext(energy: Energy(system: power), adapterConnected: false, lowPower: true)
        let plugged = EnergyUsageContext(energy: Energy(system: power), adapterConnected: true, lowPower: true)
        store.record(power, uptime: 10, date: base.addingTimeInterval(10), context: unplugged)
        store.record(power, uptime: 15, date: base.addingTimeInterval(15), context: unplugged)
        store.record(power, uptime: 20, date: base.addingTimeInterval(20), context: plugged)
        store.record(power, uptime: 25, date: base.addingTimeInterval(25), context: plugged)
        store.finish()

        let snapshot = await EnergyUsageStore(url: url).snapshot(range: range, bins: [range])
        XCTAssertEqual(snapshot.total.wattSeconds, 1500)
        XCTAssertEqual(snapshot.breakdown.supply(.battery, total: snapshot.total), 300)
        XCTAssertEqual(snapshot.breakdown.supply(.adapter, total: snapshot.total), 300)
        XCTAssertEqual(snapshot.breakdown.supply(.unknown, total: snapshot.total), 900)
        XCTAssertEqual(snapshot.breakdown.mode(.on).wattSeconds, 900)
        XCTAssertEqual(snapshot.binBreakdowns[0].mode(.on).seconds, 15)
    }
}
