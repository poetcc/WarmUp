import Foundation
import IOKit
import IOKit.ps
import Network
import WarmCore

/// All mutable hardware state is confined to SystemMonitor's serial sampling queue.
final class ExtendedMonitor {
  private let path = NWPathMonitor()
  private var priorTicks: [UInt32] = []
  private var net = RateMeter(), disk = RateMeter()
  private var teleCount: Int64?, teleChanged = 0.0
  init() { path.start(queue: DispatchQueue(label: "warmup.network-path", qos: .utility)) }
  deinit { path.cancel() }
  func reset() {
    wu_smc_close()
    priorTicks = []
    net = RateMeter()
    disk = RateMeter()
    teleCount = nil
    teleChanged = 0
    wu_reset_cpu()
    energyRails.reset()
    cpuCores.reset()
  }
  private let energyRails = EnergyRails()
  private let cpuCores = CPUCoreMonitor()
  static let model = sysString("hw.model")
  static func sysString(_ key: String) -> String {
    var n = 0
    guard sysctlbyname(key, nil, &n, nil, 0) == 0, n > 0 else { return "未知" }
    var bytes = [CChar](repeating: 0, count: n)
    return sysctlbyname(key, &bytes, &n, nil, 0) == 0 ? String(cString: bytes) : "未知"
  }
  static func property(_ service: io_object_t, _ key: String) -> Any? {
    IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
      .takeRetainedValue()
  }
  func collect(_ s: inout SystemSample) {
    let t = s.sampledAt
    var ticks = Array(repeating: UInt32(0), count: ProcessInfo.processInfo.processorCount * 4)
    let cores = Int(wu_core_ticks(&ticks, Int32(ticks.count)))
    if cores > 0, priorTicks.count == ticks.count {
      s.cores = (0..<cores).map { core in
        let base = core * 4
        let delta = (0..<4).map { Double(ticks[base + $0] &- priorTicks[base + $0]) }
        let total = delta.reduce(0, +)
        return total > 0 ? 1 - delta[Int(CPU_STATE_IDLE)] / total : nil
      }
    }
    priorTicks = cores > 0 ? ticks : []
    s.cpuCoreGroups = cpuCores.sample(at: t, loads: s.cores)
    let service = IOServiceGetMatchingService(
      kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    var props: [String: Any] = [:]
    if service != 0 {
      defer { IOObjectRelease(service) }
      for key in [
        "PowerTelemetryData", "Temperature", "Voltage", "InstantAmperage", "Amperage",
        "ExternalConnected", "DesignCapacity", "AppleRawMaxCapacity", "CycleCount",
        "AdapterDetails", "BatteryData",
      ] {
        props[key] = Self.property(service, key)
      }
      s.batteryPresent = true
    }
    let counter =
      ((props["PowerTelemetryData"] as? [String: Any])?["SystemLoadAccumulatorCount"] as? NSNumber)?
      .int64Value
    if counter != teleCount {
      teleCount = counter
      teleChanged = t
    }
    let adapterDetails = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any]
    let adapterRating = (adapterDetails?[kIOPSPowerAdapterWattsKey] as? NSNumber)?.doubleValue
    s.energy = Energy.read(props, systemSMC: wu_smc_read("PSTR"),
      fresh: counter == nil || t - teleChanged < 15, externalAdapterRating: adapterRating)
    s.energy.rails = energyRails.sample(at: t)
    let p = path.currentPath
    s.networkType =
      p.status != .satisfied
      ? "未连接或未知"
      : p.usesInterfaceType(.wifi) ? "Wi-Fi" : p.usesInterfaceType(.wiredEthernet) ? "以太网" : "其他连接"
    let names = Set(p.availableInterfaces.filter { p.usesInterfaceType($0.type) }.map(\.name))
    var ptr: UnsafeMutablePointer<ifaddrs>?
    if getifaddrs(&ptr) == 0 {
      defer { freeifaddrs(ptr) }
      var it = ptr
      var rx: UInt64 = 0
      var tx: UInt64 = 0
      var used: [String] = []
      while let node = it {
        let i = node.pointee
        it = i.ifa_next
        let name = String(cString: i.ifa_name)
        guard i.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), names.contains(name),
          let raw = i.ifa_data
        else { continue }
        let d = raw.assumingMemoryBound(to: if_data.self).pointee
        rx += UInt64(d.ifi_ibytes)
        tx += UInt64(d.ifi_obytes)
        used.append(name)
      }
      if !used.isEmpty {
        s.networkRate = net.rate(used.sorted().joined(separator: ","), rx, tx, t)
      } else {
        net = RateMeter()
      }
    }
    var iterator: io_iterator_t = 0
    if IOServiceGetMatchingServices(
      kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS
    {
      defer { IOObjectRelease(iterator) }
      var ids: [UInt64] = []
      var rd: UInt64 = 0
      var wr: UInt64 = 0
      while case let dev = IOIteratorNext(iterator), dev != 0 {
        defer { IOObjectRelease(dev) }
        guard let d = Self.property(dev, "Statistics") as? [String: Any],
          let r = d["Bytes (Read)"] as? NSNumber, let w = d["Bytes (Write)"] as? NSNumber
        else { continue }
        var id: UInt64 = 0
        if IORegistryEntryGetRegistryEntryID(dev, &id) == KERN_SUCCESS {
          ids.append(id)
          rd += r.uint64Value
          wr += w.uint64Value
        }
      }
      if !ids.isEmpty {
        s.diskRate = disk.rate(ids.sorted().description, rd, wr, t)
      } else {
        disk = RateMeter()
      }
    }
  }
}
private final class EnergyRails {
  private var handle = wu_rails_open()
  deinit { wu_rails_close(handle) }
  func reset() {
    wu_rails_close(handle)
    handle = wu_rails_open()
  }
  func sample(at t: Double) -> [String: Watts] {
    var watts = [-1.0, -1, -1, -1, -1]
    wu_rails_sample(handle, t, &watts)
    var result: [String: Watts] = [:]
    for (i, name) in ["CPU", "GPU", "内存", "显示引擎", "神经网络引擎"].enumerated() where watts[i] >= 0 {
      result[name] = Watts(value: watts[i], source: "IOReport · Energy Model", estimated: true)
    }
    return result
  }
}
