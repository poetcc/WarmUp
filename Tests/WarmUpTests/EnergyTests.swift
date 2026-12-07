import XCTest

@testable import WarmUp

final class EnergyTests: XCTestCase {
  private func sample(ac: Bool, input: Double?, system: Double?, pack: Double?, fresh: Bool = true)
    -> Energy
  {
    var tel: [String: Any] = [:]
    tel["SystemPowerIn"] = input.map { $0 * 1000 }
    tel["SystemLoad"] = system.map { $0 * 1000 }
    tel["BatteryPower"] = pack.map { $0 * 1000 }
    return Energy.read(
      ["ExternalConnected": ac, "PowerTelemetryData": tel, "AdapterDetails": ["Watts": 140]],
      systemSMC: -1, fresh: fresh)
  }
  func testSourceTransitionsAndSplit() {
    let charging = sample(ac: true, input: 40, system: 18, pack: 22)
    XCTAssertEqual(
      charging.edges,
      [
        FlowEdge(from: .adapter, to: .pack, power: 22),
        FlowEdge(from: .adapter, to: .mac, power: 18),
      ])
    let hybrid = sample(ac: true, input: 10, system: 20, pack: -10)
    XCTAssertTrue(hybrid.balanced)
    XCTAssertTrue(hybrid.shares.contains("50%"))
    XCTAssertEqual(hybrid.edges, [
      FlowEdge(from: .pack, to: .mac, power: 10),
      FlowEdge(from: .adapter, to: .mac, power: 10),
    ])
    let unplug = sample(ac: false, input: 40, system: nil, pack: -12)
    XCTAssertEqual(unplug.adapter?.value, 0)
    XCTAssertEqual(unplug.system?.estimated, true)
    XCTAssertEqual(unplug.edges, [FlowEdge(from: .pack, to: .mac, power: 12)])
    let replug = sample(ac: true, input: 20, system: 20, pack: 0)
    XCTAssertEqual(replug.edges, [FlowEdge(from: .adapter, to: .mac, power: 20)])
  }
  func testAssistedSupplyKeepsMeasuredInputWhenSamplesDoNotBalance() {
    let hybrid = sample(ac: true, input: 21, system: 46, pack: -7)
    XCTAssertTrue(hybrid.batteryAssisted)
    XCTAssertFalse(hybrid.balanced)
    XCTAssertEqual(hybrid.edges, [
      FlowEdge(from: .pack, to: .mac, power: 7),
      FlowEdge(from: .adapter, to: .mac, power: 21),
    ])
    XCTAssertEqual(hybrid.system?.value, 46)
    XCTAssertEqual(hybrid.shares, "占比待确认")
    XCTAssertEqual(hybrid.assistedFlowNote, "两路输入与整机读数暂未对齐")
  }

  func testAssistedSupplyEstimatesMissingInputOnlyFromPositiveResidual() {
    let estimated = sample(ac: true, input: nil, system: 34, pack: -9)
    XCTAssertEqual(estimated.assistedAdapterSupply, FlowEdge(from: .adapter, to: .mac, power: 25, estimated: true))
    XCTAssertNil(estimated.adapter)
    XCTAssertEqual(estimated.rated, 140)
    XCTAssertFalse(estimated.balanced)

    for system in [nil, 5, 9, 9.1] {
      let unknown = sample(ac: true, input: nil, system: system, pack: -9)
      XCTAssertEqual(unknown.edges, [
        FlowEdge(from: .pack, to: .mac, power: 9),
        FlowEdge(from: .adapter, to: .mac, power: nil),
      ])
    }
  }

  func testAssistedSharesFollowSourceFlowsAndRequireKnownSystem() {
    let close = sample(ac: true, input: 19, system: 28, pack: -6)
    XCTAssertTrue(close.balanced)
    XCTAssertEqual(close.shares, "约 适配器 76%  ·  电池 24%")
    let noSystem = sample(ac: true, input: 19, system: nil, pack: -6)
    XCTAssertEqual(noSystem.assistedAdapterSupply?.power, 19)
    XCTAssertEqual(noSystem.assistedFlowNote, "整机功耗暂不可读")
    XCTAssertEqual(noSystem.shares, "占比待确认")
  }
  func testBadOrMissingReadingsAndDesktop() {
    let mismatched = sample(ac: true, input: 10, system: 35, pack: 20)
    XCTAssertFalse(mismatched.balanced)
    XCTAssertEqual(mismatched.shares, "占比待确认")
    let unknown = sample(ac: true, input: nil, system: nil, pack: nil)
    XCTAssertEqual(unknown.rated, 140)
    XCTAssertNil(unknown.adapter)
    XCTAssertEqual(unknown.edges, [FlowEdge(from: .adapter, to: .mac, power: nil)])
    XCTAssertNil(sample(ac: true, input: 30, system: 20, pack: 10, fresh: false).system)
    let desktop = Energy.read([:], systemSMC: 18)
    XCTAssertNil(desktop.pack)
    XCTAssertEqual(desktop.system?.value, 18)
    XCTAssertEqual(desktop.edges, [FlowEdge(from: .unknownSource, to: .mac, power: nil)])
    XCTAssertNil(sample(ac: true, input: 2000, system: -10, pack: 1000).pack)
  }
  func testMacHasIncomingGuideWhenConnectedPowerReadingIsMissing() {
    let missingBattery = sample(ac: true, input: 45, system: 22, pack: nil)
    XCTAssertEqual(missingBattery.edges, [FlowEdge(from: .adapter, to: .mac, power: nil)])
    let unplugged = sample(ac: false, input: nil, system: 12, pack: nil)
    XCTAssertEqual(unplugged.edges, [FlowEdge(from: .pack, to: .mac, power: nil)])

    var telemetry = SystemSample()
    telemetry.energy = Energy.read([:], systemSMC: 18)
    telemetry.powerAdapterConnected = true
    XCTAssertEqual(telemetry.flowEnergy.edges, [FlowEdge(from: .adapter, to: .mac, power: nil)])
    XCTAssertNil(telemetry.energy.connected)
    XCTAssertTrue(Energy().edges.isEmpty)
  }

  func testChargingWithUnbalancedOrMissingInputKeepsMacConnected() {
    let mismatched = sample(ac: true, input: 10, system: 35, pack: 20)
    XCTAssertEqual(mismatched.edges, [
      FlowEdge(from: .adapter, to: .pack, power: 20),
      FlowEdge(from: .adapter, to: .mac, power: nil),
    ])
    let missing = sample(ac: true, input: nil, system: 18, pack: 20)
    XCTAssertEqual(missing.edges, [
      FlowEdge(from: .adapter, to: .pack, power: 20),
      FlowEdge(from: .adapter, to: .mac, power: 18, estimated: true),
    ])
    let unbalanced = sample(ac: true, input: 36, system: 9, pack: 20)
    XCTAssertEqual(unbalanced.edges.last, FlowEdge(from: .adapter, to: .mac, power: 16, estimated: true))
    XCTAssertFalse(unbalanced.balanced)
  }

  func testFlowWidthRespondsToAbsoluteWattsWithoutClippingMacPort() {
    for compact in [false, true] {
      let powers = [2.0, 10, 30, 65, 140, 400]
      let widths = powers.map { FlowBandScale.width(for: $0, compact: compact) }
      for (lower, upper) in zip(widths, widths.dropFirst()) {
        XCTAssertLessThan(lower, upper)
      }
      XCTAssertLessThan(2 * FlowBandScale.width(for: 400, compact: compact), compact ? 50 : 64)
    }
  }
  func testDischargeSourcesAndNestedBatteryCapacity() {
    let data: [String: Any] = [
      "ExternalConnected": false, "Voltage": 12000, "InstantAmperage": -1600,
      "PowerTelemetryData": ["SystemLoad": 20100],
      "BatteryData": ["DesignCapacity": 6000, "AppleRawMaxCapacity": 5700],
    ]
    let direct = Energy.read(data, systemSMC: 20.6)
    XCTAssertEqual(direct.system, Watts(value: 20.6, source: "SMC PSTR"))
    XCTAssertEqual(direct.health ?? 0, 95, accuracy: 0.001)
    let telemetry = Energy.read(data, systemSMC: -1)
    XCTAssertEqual(telemetry.system, Watts(value: 20.1, source: "SystemLoad"))
    let fallback = Energy.read(data, systemSMC: -1, fresh: false)
    XCTAssertEqual(fallback.system, Watts(value: 19.2, source: "电池放电估算 · 电池电压 × 电流", estimated: true))
  }
  func testAdapterNameplateDoesNotBecomeLiveInput() {
    let rated = Energy.read(["ExternalConnected": true], systemSMC: 12, externalAdapterRating: 80)
    XCTAssertEqual(rated.rated, 80)
    XCTAssertNil(rated.adapter)
    XCTAssertFalse(rated.balanced)

    let disconnected = Energy.read(["ExternalConnected": false, "AdapterDetails": ["Watts": 80]],
                                   systemSMC: 12, externalAdapterRating: 80)
    XCTAssertNil(disconnected.rated)
    XCTAssertEqual(disconnected.adapter?.value, 0)
  }
  func testFixedHistoryCounterResetAndWakeGap() {
    var meter = RateMeter()
    XCTAssertNil(meter.rate("en0", 0, 0, 0))
    XCTAssertEqual(meter.rate("en0", 20, 40, 2), [10, 20])
    XCTAssertNil(meter.rate("en0", 30, 50, 30))
    XCTAssertNil(meter.rate("en1", 50, 80, 31))
    var h = History()
    for i in 0...1500 { h.add(PointSample(t: Double(i), watts: 10)) }
    XCTAssertEqual(h.recent(900).count, 901)
    XCTAssertEqual(h.recent(60).first?.t, 1440)
  }
  func testSessionComparisonAndSourceChange() {
    let e = sample(ac: true, input: 10, system: 10, pack: 0)
    var c = EnergyComparison()
    let points = (0...10).map {
      PointSample(t: Double($0), source: e.system?.source, ac: true, watts: 10)
    }
    c.begin(points, at: 10, energy: e)
    XCTAssertEqual(c.before, 10)
    for i in 11...15 { c.record(sample(ac: true, input: 25, system: 25, pack: 0), at: Double(i)) }
    XCTAssertEqual(c.during.value, 25)
    c.ended = 15
    c.last = nil
    for i in 16...20 { c.record(e, at: Double(i)) }
    XCTAssertEqual(c.after.value, 10)
    c.record(sample(ac: false, input: nil, system: 10, pack: -10), at: 21)
    XCTAssertTrue(c.changed)
  }
}
