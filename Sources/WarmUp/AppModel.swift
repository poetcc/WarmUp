import AppKit
import Foundation
import Combine
import IOKit.ps

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    @Published var sample = SystemSample()
    @Published var phase: RunPhase = .idle
    @Published var level: HeatLevel = .balanced {
        didSet { refreshHolding() }
    }
    @Published var manualHold = false {
        didSet { refreshHolding() }
    }
    @Published var holdStrength = 0.55 {
        didSet { refreshHolding() }
    }
    var holdTarget: Double { manualHold ? holdStrength : level.duty }
    var holdLabel: String { manualHold ? "自定义 \(Int(holdStrength * 100))%" : level.rawValue }
    @Published var warmSeconds = 90
    @Published var holdMinutes = 30
    @Published var holdAfter = true
    @Published var remaining = 0
    @Published var progress = 0.0
    @Published var notice = "短时计算产热 · 风扇由系统自动管理"
    @Published var duty = 0.0
    @Published var workerGPU = 0.0
    @Published var workerCPU = 0.0
    @Published var gpuAvailable = false
    @Published var swapGrowthMB = 0.0
    @Published var swapRateMB = 0.0
    @Published var memoryPressure = 0
    @Published var floatingVisible = false
    @Published var page = StudioPage.warm
    var hasStartedGaugeSweep = false
    var history = History()
    let energyUsage = EnergyUsageStore()
    var comparison = EnergyComparison()
    var menuVisible = false
    private var generation = 0
    private var suspended = false
    private var powerSource: CFRunLoopSource?
    let chip = SystemMonitor.chipName
    private let monitor = SystemMonitor()
    private var timer: Timer?
    private var pressureSource: DispatchSourceMemoryPressure?
    private var observers: [NSObjectProtocol] = []
    private var process: Process?
    private var inputPipe: Pipe?
    private var outputPipe: Pipe?
    private var outputBuffer = Data()
    private var runID = UUID()
    private var sessionStart = 0.0
    private var warmDuration = 90
    private var holdDuration = 1800
    private var baselineSwap: UInt64 = 0
    private var lastSwapOut: UInt64 = 0
    private var lastSampleTime = 0.0
    private var lastReportTime = 0.0
    private var reduced = false
    private var sampling = false
    var active: Bool { phase == .heating || phase == .holding }
    var thermalText: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "正常"
        case .fair: return "偏高"
        case .serious: return "严重"
        case .critical: return "临界"
        @unknown default: return "未知"
        }
    }
    var fanText: String {
        if sample.fanCount == 0 || ["Mac16,12","Mac16,13"].contains(ExtendedMonitor.model) { return "无风扇" }
        guard sample.fanRPM.contains(where: { $0 != nil }) else { return "不可用" }
        return sample.fanRPM.map { $0.map { String(Int($0.rounded())) } ?? "—" }.joined(separator: " / ") + " RPM"
    }
    var temperatureText: String { sample.temperature.map { String(format: "%.0f°C", $0) } ?? "不可用" }
    var gpuTemperatureText: String { sample.gpuTemperature.map { String(format: "%.0f°C", $0) } ?? "不可用" }
    var gpuText: String { percent(sample.gpu) }
    var clockText: String { String(format: "%02d:%02d", max(0, remaining) / 60, max(0, remaining) % 60) }
    init() {
        signal(SIGPIPE, SIG_IGN)
        refreshMemoryPressure()
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self, weak pressure] in
            guard let self, let data = pressure?.data else { return }
            self.memoryPressure = data.contains(.critical) ? 2 : data.contains(.warning) ? 1 : 0
            if self.active { self.enforceSafety() }
        }
        pressure.resume(); pressureSource = pressure
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.suspended = true
                self?.generation += 1
                self?.energyUsage.interrupt()
                self?.stop(reason: "电脑即将休眠，已停止计算")
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in if self?.active == true { self?.enforceSafety() } }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.tick(force: true) }
        })
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.resetAfterWake() }
        })
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let model = Unmanaged<AppModel>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in model.tick(force: true) }
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue() {
            powerSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let timer { timer.tolerance = 0.12; RunLoop.main.add(timer, forMode:.common) }
        tick(force: true)
    }
    private func refreshMemoryPressure() {
        var level: Int32 = 0
        var size = MemoryLayout.size(ofValue: level)
        if sysctlbyname("kern.memorystatus_vm_pressure_level",&level,&size,nil,0) == 0 {
            memoryPressure = level >= 4 ? 2 : level == 2 ? 1 : 0
        }
    }
    private func resetAfterWake() {
        refreshMemoryPressure()
        generation += 1; suspended = false
        monitor.reset(); history = History(); comparison = EnergyComparison()
        energyUsage.interrupt()
        sample = SystemSample(); lastSampleTime = 0; swapRateMB = 0
        tick(force: true)
    }
    func start() {
        guard !active, sample.memoryValid else { notice = "正在获取内存与交换数据，请稍后开始"; return }
        guard ProcessInfo.processInfo.systemUptime - sample.sampledAt < 4 else { notice = "监控数据已过期，请稍后重试"; return }
        baselineSwap = sample.swapUsed; swapGrowthMB = 0
        lastSwapOut = sample.swapOut; lastSampleTime = sample.sampledAt
        switch SafetyPolicy.evaluate(safetyInput()) {
        case .normal: break
        case .reduce, .stop:
            if memoryPressure > 0 { notice = "内存压力偏高，暂缓暖机" }
            else if ProcessInfo.processInfo.thermalState != .nominal { notice = "系统热压力偏高，暂缓暖机" }
            else { notice = "系统正在大量换出内存，暂缓暖机" }
            return
        }
        if let battery = sample.battery, battery <= 15 && !sample.pluggedIn { notice = "电量不足 15%，请先连接电源"; return }
        warmDuration = warmSeconds; holdDuration = holdMinutes * 60
        sessionStart = ProcessInfo.processInfo.systemUptime
        comparison.begin(history.recent(30), at: sessionStart, energy: sample.energy)
        remaining = warmDuration; progress = 0; phase = .heating
        notice = "高负载运行中，可能卡顿，建议暂时停止其他操作"
        reduced = false; duty = 1; workerGPU = 0; workerCPU = 0
        spawnWorker()
        sendConfiguration()
    }
    private func spawnWorker() {
        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        child.arguments = ["--worker"]
        child.standardInput = input; child.standardOutput = output; child.standardError = FileHandle.nullDevice
        let id = UUID(); runID = id; outputBuffer = Data()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            Task { @MainActor in
                guard let self, self.runID == id else { return }
                self.outputBuffer.append(data)
                while let newline = self.outputBuffer.firstIndex(of: 10) {
                    let line = self.outputBuffer[..<newline]
                    self.outputBuffer.removeSubrange(...newline)
                    if let report = try? JSONDecoder().decode(WorkerReport.self, from: line) {
                        self.workerGPU = report.gpuBusy; self.workerCPU = report.cpuBusy; self.gpuAvailable = report.gpuAvailable
                        self.lastReportTime = ProcessInfo.processInfo.systemUptime
                        if let error = report.error { self.stop(reason: error, protected: true) }
                    }
                }
            }
        }
        child.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self, self.runID == id, self.active else { return }
                self.stop(reason: "计算进程已结束，负载已释放", protected: true)
            }
        }
        do {
            try child.run(); process = child; inputPipe = input; outputPipe = output
            lastReportTime = ProcessInfo.processInfo.systemUptime
        } catch { stop(reason: "无法启动计算进程：\(error.localizedDescription)", protected: true) }
    }
    func stop(reason: String = "已停止，监控继续运行", protected: Bool = false) {
        let wasActive = active
        if wasActive { comparison.ended = ProcessInfo.processInfo.systemUptime; comparison.last = nil }
        phase = protected ? .paused : .idle
        runID = UUID()
        outputPipe?.fileHandleForReading.readabilityHandler = nil
        try? inputPipe?.fileHandleForWriting.close()
        if let child = process, child.isRunning { child.terminate() }
        process = nil; inputPipe = nil; outputPipe = nil
        duty = 0; workerGPU = 0; workerCPU = 0; remaining = 0; reduced = false
        if wasActive || protected { notice = reason }
    }
    private func complete() {
        stop(reason: "本轮已结束，计算负载已释放")
        phase = .finished; progress = 1
        NSSound(named: "Glass")?.play()
    }
    private func tick(force: Bool = false) {
        guard !suspended else { return }
        let foreground = menuVisible || floatingVisible || NSApp?.windows.contains(where: { $0.canBecomeMain && $0.isVisible && $0.occlusionState.contains(.visible) }) == true
        if !force && !active && !foreground && ProcessInfo.processInfo.systemUptime - sample.sampledAt < 2.8 { return }
        let epoch = generation
        if active {
            let now = ProcessInfo.processInfo.systemUptime
            if now - sample.sampledAt > 5 { stop(reason: "监控数据中断，已停止计算", protected: true) }
            else if now - lastReportTime > 8 { stop(reason: "计算进程响应超时，已停止计算", protected: true) }
        }
        guard !sampling else { return }
        sampling = true
        monitor.sample { [weak self] s in
            guard let self else { return }
            self.sampling = false
            guard epoch == self.generation, !self.suspended else { return }
            let elapsed = max(0.1, s.sampledAt - self.lastSampleTime)
            let delta = s.swapOut >= self.lastSwapOut ? s.swapOut - self.lastSwapOut : 0
            let rate = Double(delta) / elapsed / 1048576
            self.swapRateMB = self.lastSampleTime > 0 ? self.swapRateMB * 0.5 + rate * 0.5 : 0
            self.lastSampleTime = s.sampledAt; self.lastSwapOut = s.swapOut
            self.history.add(PointSample(t:s.sampledAt,source:s.energy.system?.source,ac:s.energy.connected,active:self.active,cpu:s.cpuValid ? s.cpu : nil,gpu:s.gpu,ram:s.vmValid ? s.memoryFraction : nil,watts:s.energy.system?.value))
            self.comparison.record(s.energy,at:s.sampledAt)
            let energyContext = EnergyUsageContext(energy: s.energy, adapterConnected: s.powerAdapterConnected,
                                                   lowPower: s.lowPowerMode)
            self.energyUsage.record(s.energy.system, uptime: s.sampledAt, date: s.wallTime, context: energyContext)
            self.sample = s
            if self.active {
                self.swapGrowthMB = Double(s.swapUsed >= self.baselineSwap ? s.swapUsed - self.baselineSwap : 0) / 1048576
                self.updateSession()
            }
        }
    }
    private func safetyInput() -> SafetyInput {
        SafetyInput(thermal: ProcessInfo.processInfo.thermalState.rawValue, pressure: memoryPressure, swapGrowthMB: swapGrowthMB, swapRateMB: swapRateMB, metricsAvailable: sample.memoryValid)
    }
    private func enforceSafety() {
        let input = safetyInput()
        reduced = SafetyPolicy.memoryLimited(input)
        switch SafetyPolicy.evaluate(input) {
        case .normal: break
        case .reduce(let message): duty = min(duty, SafetyPolicy.dutyLimit(input)); notice = message
        case .stop(let message): stop(reason: message, protected: true)
        }
    }
    private func updateSession() {
        enforceSafety(); guard active else { return }
        if let battery = sample.battery, battery <= 10 && !sample.pluggedIn { stop(reason: "电量低于 10%，已停止计算", protected: true); return }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - sessionStart
        // Once holding has begun, toggling the warm-up preference doesn't interrupt it.
        let timeline = SessionTimeline(warmDuration: warmDuration, holdDuration: holdDuration)
        switch timeline.stage(elapsed: elapsed, holdAfter: phase == .holding || holdAfter) {
        case .heating(let seconds, let fraction):
            remaining = seconds; progress = fraction
            duty = SafetyPolicy.dutyLimit(safetyInput())
            if duty == 1 { notice = "全速暖机中，可能卡顿，建议暂时停止其他操作" }
        case .holding(let seconds, let fraction):
            if phase != .holding {
                phase = .holding; duty = min(holdTarget, SafetyPolicy.dutyLimit(safetyInput()))
                NSSound(named: "Glass")?.play()
            }
            remaining = seconds; progress = fraction
            let external = max(0, sample.cpu - workerCPU)
            duty = SafetyPolicy.holdDuty(target: holdTarget, manual: manualHold, externalCPU: external, previous: duty, limit: SafetyPolicy.dutyLimit(safetyInput()))
            if case .normal = SafetyPolicy.evaluate(safetyInput()) {
                notice = manualHold ? "无级保温 · 设定 \(Int(holdStrength * 100))% · 0% 暂停产热，计时继续" : "\(level.rawValue)保温 · 自动调节额外负载，非机身恒温"
            }
        case .complete:
            complete(); return
        }
        sendConfiguration()
    }
    private func sendConfiguration() {
        guard active else { return }
        let totalRemaining = max(1, Double(warmDuration + holdDuration + 5) - (ProcessInfo.processInfo.systemUptime-sessionStart))
        // Back off GPU work when another app is using it. The worker report is own busy time, not system utilization.
        let externalGPU = max(0, (sample.gpuDriverUsage ?? workerGPU) - workerGPU)
        let gpuDuty = phase == .holding ? SafetyPolicy.gpuDuty(cpuDuty: duty, manual: manualHold, externalGPU: externalGPU) : duty
        let c = WorkerConfig(cpu: duty, gpu: gpuDuty, reduced: reduced, lifetime: totalRemaining)
        guard let data = try? JSONEncoder().encode(c) else { return }
        do { try inputPipe?.fileHandleForWriting.write(contentsOf: data + Data([10])) }
        catch { stop(reason: "计算连接中断，已停止", protected: true) }
    }
    private func refreshHolding() {
        guard phase == .holding else { return }
        updateSession()
    }
    func selectLevel(_ selected: HeatLevel) {
        level = selected
        holdStrength = selected.duty
        manualHold = false
    }
    func toggleFloating() {
        floatingVisible.toggle()
        if floatingVisible { FloatingController.shared.show(model: self) } else { FloatingController.shared.hide() }
    }
}
