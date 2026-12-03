import Foundation
import IOKit
import IOKit.ps
import WarmCore

struct SystemSample {
    var energy = Energy()
    var cores: [Double?] = []
    var cpuCoreGroups: [CPUCoreGroup] = []
    var cached: UInt64 = 0
    var vmValid = false
    var networkType = "检测中"
    var networkRate: [Double]?, diskRate: [Double]?
    var cpu = 0.0
    var cpuValid = false
    var gpu: Double?
    var gpuDriverUsage: Double?
    var gpuUsageSource: String?
    var memoryUsed: UInt64 = 0
    var memoryApp: UInt64 = 0
    var memoryWired: UInt64 = 0
    var memoryCompressed: UInt64 = 0
    var memoryTotal: UInt64 = 1
    var swapUsed: UInt64 = 0
    var swapOut: UInt64 = 0
    var memoryValid = false
    var battery: Int?
    var batteryCharging = false
    var pluggedIn = true
    var powerAdapterConnected: Bool?
    var lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    var batteryPresent = false
    var fanRPM: [Double?] = []
    var fanCount: Int?
    var temperature: Double?
    var gpuTemperature: Double?
    var temperatureLabel = "CPU 温度"
    var diskFree: Int64 = 0
    var diskTotal: Int64 = 0
    var sampledAt = ProcessInfo.processInfo.systemUptime
    var wallTime = Date()
    var memoryFraction: Double { min(1, Double(memoryUsed) / Double(max(1, memoryTotal))) }
}
final class SystemMonitor {
    private let queue = DispatchQueue(label: "warmup.monitor", qos: .utility)
    private lazy var extended = ExtendedMonitor()
    private var gpuActivity = wu_gpu_activity_open()
    deinit { wu_gpu_activity_close(gpuActivity) }
    func reset() {
        queue.async {
            self.extended.reset()
            wu_gpu_activity_close(self.gpuActivity)
            self.gpuActivity = wu_gpu_activity_open()
            self.temperatures = nil
            self.ticks = 0
        }
    }
    private var temperatures: (cpu: [String], gpu: [String])?
    private var fanCount: Int?
    private func collectThermals(_ sample: inout SystemSample) {
        // Discover the keys exposed by this machine once per connection.
        if temperatures == nil || (temperatures?.cpu.isEmpty == true && ticks % 30 == 0) {
            let capacity = 1024
            var buffer = [CChar](repeating: 0, count: capacity * 5)
            let count = wu_smc_temperature_keys(&buffer, Int32(capacity))
            let keys = buffer.withUnsafeBufferPointer { bytes in
                (0..<Int(count)).map { String(cString: bytes.baseAddress! + $0 * 5) }
            }
            temperatures = (keys.filter { !$0.hasPrefix("Tg") }, keys.filter { $0.hasPrefix("Tg") })
        }
        func temperature(_ key: String) -> Double? {
            let value = key.withCString(wu_smc_read)
            return (10...130).contains(value) ? value : nil
        }
        // Apple Silicon may expose inactive slots which report a fixed 40 °C.
        func hotspot(_ keys: [String]) -> Double? {
            keys.compactMap(temperature).filter { $0 != 40 }.max()
        }
        if let cpu = temperatures.flatMap({ hotspot($0.cpu) }) {
            sample.temperature = cpu
            sample.temperatureLabel = "CPU 温度 · 已读测点最高"
        } else if let die = temperature("TCMb") {
            sample.temperature = die
            sample.temperatureLabel = "CPU 芯片温度"
        } else if let proximity = temperature("TC0P") {
            sample.temperature = proximity
            sample.temperatureLabel = "CPU 邻近温度"
        }
        sample.gpuTemperature = temperatures.flatMap { hotspot($0.gpu) } ?? temperature("TG0D")
        if sample.batteryPresent, sample.energy.temperature == nil,
           let hottest = ["TB0T", "TB1T", "TB2T"].compactMap(temperature).max() {
            sample.energy.temperature = hottest
            sample.energy.temperatureLabel = "电池温度 · SMC 测点最高"
        }

        if ticks % 30 == 0 || fanCount == nil {
            let count = wu_smc_read("FNum")
            fanCount = (0...8).contains(count) ? Int(count) : nil
        }
        sample.fanCount = fanCount
        // Some models return live tachometers even when the fan count is unavailable.
        let fanLimit = fanCount ?? 4
        let readings = (0..<fanLimit).map { index -> Double? in
            let rpm = "F\(index)Ac".withCString(wu_smc_read)
            return (0...16000).contains(rpm) ? rpm : nil
        }
        sample.fanRPM = fanCount == nil
            ? Array(readings.prefix((readings.lastIndex { $0 != nil } ?? -1) + 1))
            : readings
    }
    private var ticks = 0
    private var diskFree: Int64 = 0
    private var diskTotal: Int64 = 0
    func sample(_ completion: @escaping (SystemSample) -> Void) {
        queue.async {
            let m = wu_metrics()
            var s = SystemSample()
            s.cached = m.cached; s.vmValid = m.valid_memory != 0
            s.cpu = m.cpu; s.cpuValid = m.valid_cpu != 0
            s.memoryUsed = m.memory_used; s.memoryTotal = m.memory_total
            s.memoryApp = m.memory_app; s.memoryWired = m.memory_wired
            s.memoryCompressed = m.memory_compressed
            s.swapUsed = m.swap_used; s.swapOut = m.swapout_bytes
            s.memoryValid = m.valid_memory != 0 && m.valid_swap != 0
            if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
               let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
                for source in sources {
                    guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                          d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
                    s.batteryPresent = true
                    s.batteryCharging = d[kIOPSIsChargingKey] as? Bool == true
                    if let current = d[kIOPSCurrentCapacityKey] as? Int, let maxCap = d[kIOPSMaxCapacityKey] as? Int, maxCap > 0 {
                        s.battery = min(100, max(0, current * 100 / maxCap))
                    }
                    let source = d[kIOPSPowerSourceStateKey] as? String
                    s.pluggedIn = source == kIOPSACPowerValue
                    if source == kIOPSACPowerValue { s.powerAdapterConnected = true }
                    if source == kIOPSBatteryPowerValue { s.powerAdapterConnected = false }
                }
            }
            self.extended.collect(&s)
            s.gpuDriverUsage = Self.gpuUsage()
            let activity = wu_gpu_activity_sample(self.gpuActivity, s.sampledAt)
            if (0...1).contains(activity) {
                s.gpu = activity
                s.gpuUsageSource = "IOReport · 采样间隔内活跃时间"
            } else if let driver = s.gpuDriverUsage {
                s.gpu = driver
                s.gpuUsageSource = "IORegistry · 驱动占用"
            }
            self.collectThermals(&s)
            if self.ticks % 30 == 0 {
                if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()) {
                    self.diskFree = (attrs[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
                    self.diskTotal = (attrs[.systemSize] as? NSNumber)?.int64Value ?? 0
                }
            }
            self.ticks += 1
            s.diskFree = self.diskFree; s.diskTotal = self.diskTotal
            DispatchQueue.main.async { completion(s) }
        }
    }
    private static func gpuUsage() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var values: [Double] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            if let property = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
               let utilization = property["Device Utilization %"] as? NSNumber {
                values.append(min(1, max(0, utilization.doubleValue / 100)))
            }
            IOObjectRelease(service)
        }
        return values.max()
    }
    static var chipName: String {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else { return "Mac" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &bytes, &size, nil, 0) == 0 else { return "Mac" }
        return String(cString: bytes)
    }
}
