import Foundation

struct Watts: Equatable {
  let value: Double
  let source: String
  var estimated = false
  var text: String { (estimated ? "≈ " : "") + String(format: "%.1f W", value) }
}
struct Energy {
  var adapter: Watts?, system: Watts?, pack: Watts?  // pack positive = charging
  var connected: Bool?
  var design: Int?, full: Int?, cycles: Int?, temperature: Double?
  var temperatureLabel = "电池温度"
  var rated: Double?
  var rails: [String: Watts] = [:]
  var health: Double? {
    guard let full, let design, design > 0 else { return nil }
    return 100 * Double(full) / Double(design)
  }
  var balanced: Bool {
    guard let a = adapter?.value, let b = pack?.value, let s = system?.value, s > 0 else {
      return false
    }
    return abs(a - b - s) <= max(1.5, max(a, s) * 0.12) && !(connected == false && b > 0.25)
  }
  var shares: String {
    guard balanced, let a = adapter?.value, let b = pack?.value else { return "占比待确认" }
    let discharge = max(0, -b)
    let supply = a + discharge
    guard supply > 0 else { return "占比待确认" }
    let battery = Int((100 * discharge / supply).rounded())
    return "约 适配器 \(100 - battery)%  ·  电池 \(battery)%"
  }
  var batteryAssisted: Bool { connected == true && (pack?.value ?? 0) < -0.25 }
  var state: String {
    guard let b = pack?.value else { return "电池功率未知" }
    if b > 0.25 { return "正在充电" }
    if b < -0.25 { return batteryAssisted ? "电池辅助供电" : "电池供电" }
    return "电池待机"
  }
  static func read(_ d: [String: Any], systemSMC: Double, fresh: Bool = true,
                   externalAdapterRating: Double? = nil) -> Energy {
    var e = Energy()
    let batteryData = d["BatteryData"] as? [String: Any] ?? [:]
    let tel = fresh ? d["PowerTelemetryData"] as? [String: Any] ?? [:] : [:]
    func number(_ dict: [String: Any], _ key: String) -> Double? {
      (dict[key] as? NSNumber).map { Double($0.int64Value) }
    }
    func valid(_ x: Double?, _ range: ClosedRange<Double>) -> Double? {
      x.flatMap { range.contains($0) ? $0 : nil }
    }
    func watts(_ value: Double?, _ source: String, signed: Bool = false) -> Watts? {
      valid(value, (signed ? -400.0 : 0.0)...400).map { Watts(value: $0, source: source) }
    }
    let publicRating = valid(externalAdapterRating, 1...400)
    e.connected = (d["ExternalConnected"] as? Bool) ?? publicRating.map { _ in true }
    e.system =
      watts(valid(systemSMC, 0.01...400), "SMC PSTR")
      ?? watts(valid(number(tel, "SystemLoad"), 1...400000).map { $0 / 1000 }, "SystemLoad")
    if e.connected == false { e.adapter = Watts(value: 0, source: "适配器已断开") }
    if e.connected == true {
      e.adapter = watts(
        valid(number(tel, "SystemPowerIn"), 1...400000).map { $0 / 1000 }, "SystemPowerIn · DC")
    }
    if let v = valid(number(d, "Voltage"), 1000...30000),
      let i = valid(number(d, "InstantAmperage") ?? number(d, "Amperage"), -30000...30000)
    {
      e.pack = watts(v * i / 1e6, "电池电压 × 电流", signed: true)
      e.pack?.estimated = true
    } else {
      e.pack = watts(number(tel, "BatteryPower").map { $0 / 1000 }, "BatteryPower", signed: true)
    }
    if e.connected == false, let b = e.pack, b.value < 0, e.system == nil {
      e.system = Watts(value: -b.value, source: "电池放电估算 · " + b.source, estimated: true)
    }
    let adapter = d["AdapterDetails"] as? [String: Any] ?? [:]
    if e.connected == true {
      e.rated = publicRating ?? valid(number(adapter, "Watts"), 1...400)
    }
    e.design = valid(number(d, "DesignCapacity") ?? number(batteryData, "DesignCapacity"), 100...40000).map(Int.init)
    e.full = valid(number(d, "AppleRawMaxCapacity") ?? number(batteryData, "AppleRawMaxCapacity"), 100...40000).map(Int.init)
    e.cycles = valid(number(d, "CycleCount"), 0...20000).map(Int.init)
    e.temperature = valid(number(d, "Temperature"), 100...8000).map { $0 / 100 }
    return e
  }
}
struct PointSample {
  let t: Double
  var source: String?, ac: Bool?
  var active = false
  var cpu: Double?, gpu: Double?, ram: Double?, watts: Double?
}
struct History {
  private var slots = [PointSample?](repeating: nil, count: 901)
  private var next = 0, count = 0
  mutating func add(_ p: PointSample) {
    slots[next] = p
    next = (next + 1) % slots.count
    count = min(count + 1, slots.count)
  }
  func recent(_ seconds: Double) -> [PointSample] {
    guard let latest = slots[(next + slots.count - 1) % slots.count]?.t else { return [] }
    var result: [PointSample] = []
    for offset in 1...count {
      guard let p = slots[(next + slots.count - offset) % slots.count], latest - p.t <= seconds
      else { break }
      result.append(p)
    }
    return result.reversed()
  }
}
struct RateMeter {
  private var last: (String, UInt64, UInt64, Double)?
  mutating func rate(_ key: String, _ a: UInt64, _ b: UInt64, _ t: Double) -> [Double]? {
    defer { last = (key, a, b, t) }
    guard let old = last, old.0 == key, t > old.3, t - old.3 < 12, a >= old.1, b >= old.2 else {
      return nil
    }
    return [Double(a - old.1) / (t - old.3), Double(b - old.2) / (t - old.3)]
  }
}
struct EnergyComparison {
  struct Mean {
    var energy = 0.0, duration = 0.0
    var value: Double? { duration >= 2 ? energy / duration : nil }
    mutating func add(_ w: Double, _ seconds: Double) {
      energy += w * seconds
      duration += seconds
    }
  }
  var before: Double?, during = Mean(), after = Mean()
  var source: String?, ac: Bool?, changed = false, assisted = false
  var started: Double?, ended: Double?, last: Double?
  mutating func begin(_ samples: [PointSample], at t: Double, energy: Energy) {
    self = EnergyComparison()
    started = t
    source = energy.system?.source
    ac = energy.connected
    var mean = Mean()
    for (a, b) in zip(samples, samples.dropFirst())
    where !a.active && !b.active && b.t - a.t <= 5 && a.source == source && b.source == source
      && a.ac == ac && b.ac == ac
    {
      if let x = a.watts, let y = b.watts { mean.add((x + y) / 2, b.t - a.t) }
    }
    if mean.duration >= 8, let end = samples.last?.t, t - end <= 4 { before = mean.value }
  }
  mutating func record(_ e: Energy, at t: Double) {
    guard let start = started, t >= start, ended.map({ t - $0 <= 30 }) ?? true else { return }
    guard let w = e.system else {
      last = nil
      return
    }
    defer { last = t }
    if source == nil { source = w.source }
    if e.connected != ac || w.source != source { changed = true }
    if ended == nil, e.connected == true, (e.pack?.value ?? 0) < -0.25 { assisted = true }
    let dt = t - (last ?? t)
    guard dt > 0 && dt <= 5 else { return }
    if ended != nil { after.add(w.value, dt) } else { during.add(w.value, dt) }
  }
}
