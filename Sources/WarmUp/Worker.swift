import Foundation
import Metal
import WarmCore

// Dedicated child process. EOF, expired heartbeat, deadline and signals end all work.
final class WorkerState {
    let lock = NSLock()
    var config = WorkerConfig(cpu: 0, gpu: 0, reduced: false, lifetime: 1)
    var lastCommand = ProcessInfo.processInfo.systemUptime
    var deadline = ProcessInfo.processInfo.systemUptime + 10
    var active = true
    var batches: UInt64 = 0
    var cpuSeconds = 0.0
    var gpuSeconds = 0.0
    var gpuAvailable = false
    var error: String?
    func snapshot() -> WorkerConfig? {
        lock.lock(); defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        return active && now < deadline && now - lastCommand < 6 ? config : nil
    }
    func update(_ c: WorkerConfig) {
        lock.lock(); defer { lock.unlock() }
        config = c; lastCommand = ProcessInfo.processInfo.systemUptime
        deadline = min(deadline == 0 ? .infinity : deadline, lastCommand + max(0, min(c.lifetime, 3900)))
    }
}
func runWorker() {
    let state = WorkerState()
    state.deadline = 0
    let cores = max(1, ProcessInfo.processInfo.activeProcessorCount)
    DispatchQueue.global(qos: .userInitiated).async {
        while let line = readLine() {
            guard let data = line.data(using: .utf8), let c = try? JSONDecoder().decode(WorkerConfig.self, from: data) else { break }
            state.update(c)
        }
        exit(0)
    }
    // Wait for the first configuration; never start load just because the process exists.
    let start = ProcessInfo.processInfo.systemUptime
    while state.snapshot() == nil && ProcessInfo.processInfo.systemUptime - start < 3 { Thread.sleep(forTimeInterval: 0.02) }
    guard state.snapshot() != nil else { return }
    // GPU submission must remain runnable while CPU workers occupy the global pool.
    let submissionThread = Thread { runGPU(state) }
    submissionThread.name = "WarmUp Metal"
    submissionThread.qualityOfService = .userInitiated
    submissionThread.start()
    for index in 0..<cores {
        DispatchQueue.global(qos: .userInitiated).async {
            var seed = Float(index + 1) * 0.01
            while let c = state.snapshot() {
                let begin = ProcessInfo.processInfo.systemUptime
                let duty = min(1, max(0, c.cpu))
                let enabled = !c.reduced || index < max(1, cores / 4)
                let until = begin + (enabled ? duty * 0.025 : 0)
                var batches: UInt64 = 0
                while ProcessInfo.processInfo.systemUptime < until {
                    seed = wu_compute(2048, seed) * 0.25
                    batches += 1
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - begin
                state.lock.lock(); state.batches += batches; state.cpuSeconds += elapsed; state.lock.unlock()
                if duty < 1 || !enabled { Thread.sleep(forTimeInterval: max(0.0002, 0.025 - elapsed)) }
            }
        }
    }
    var last = ProcessInfo.processInfo.systemUptime
    while state.snapshot() != nil {
        Thread.sleep(forTimeInterval: 1)
        let now = ProcessInfo.processInfo.systemUptime
        state.lock.lock()
        let report = WorkerReport(gpuBusy: min(1, state.gpuSeconds / (now-last)), cpuBusy: min(1, state.cpuSeconds / (now-last) / Double(cores)), batches: state.batches, gpuAvailable: state.gpuAvailable, error: state.error)
        state.gpuSeconds = 0; state.cpuSeconds = 0
        state.lock.unlock()
        if let data = try? JSONEncoder().encode(report), let line = String(data: data, encoding: .utf8) { print(line); fflush(stdout) }
        last = now
    }
    exit(0)
}
private func runGPU(_ state: WorkerState) {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return }
    let source = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void warm(device float4 *out [[buffer(0)]], constant uint &loops [[buffer(1)]], uint i [[thread_position_in_grid]]) {
        float4 a = float4(0.11, 0.23, 0.37, 0.41) + float(i % 127) * 0.0001;
        float4 b = a + 0.1, c = a + 0.2, d = a + 0.3;
        float4 e = a + 0.4, f = a + 0.5, g = a + 0.6, h = a + 0.7;
        for (uint n=0; n<loops; n++) {
            a = fma(a, float4(0.99991), float4(0.000031));
            b = fma(b, float4(0.99989), float4(0.000041));
            c = fma(c, float4(0.99987), float4(0.000051));
            d = fma(d, float4(0.99983), float4(0.000061));
            e = fma(e, float4(0.99979), float4(0.000071));
            f = fma(f, float4(0.99977), float4(0.000081));
            g = fma(g, float4(0.99973), float4(0.000091));
            h = fma(h, float4(0.99971), float4(0.000101));
        }
        out[i] = a+b+c+d+e+f+g+h;
    }
    """
    do {
        let library = try device.makeLibrary(source: source, options: nil)
        guard let function = library.makeFunction(name: "warm") else { return }
        let pipeline = try device.makeComputePipelineState(function: function)
        let width = min(pipeline.maxTotalThreadsPerThreadgroup, max(32, pipeline.threadExecutionWidth * 4))
        let normalCount = 32768, reducedCount = 4096
        var buffers: [MTLBuffer] = []
        var currentCount = 0
        var slot = 0
        var pending: (command: MTLCommandBuffer, loops: UInt32)?
        var loops: UInt32 = 128
        var lastGPUEnd = 0.0
        func finish(_ command: MTLCommandBuffer, iterations: UInt32) throws {
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            let duration = max(0.0001, command.gpuEndTime - command.gpuStartTime)
            // Consecutive GPU timestamps may overlap. Count their union for telemetry.
            let busy = max(0, command.gpuEndTime - max(lastGPUEnd, command.gpuStartTime))
            lastGPUEnd = max(lastGPUEnd, command.gpuEndTime)
            state.lock.lock(); state.gpuSeconds += busy; state.lock.unlock()
            let factor = min(2, max(0.5, 0.008 / duration))
            loops = UInt32(max(16, min(4096, Double(iterations) * factor)))
        }
        state.lock.lock(); state.gpuAvailable = true; state.lock.unlock()
        while let c = state.snapshot() {
            let depth = c.gpu >= 1 && !c.reduced ? 2 : 1
            if depth == 1, let batch = pending {
                try finish(batch.command, iterations: batch.loops)
                pending = nil
            }
            if c.gpu <= 0 {
                buffers.removeAll()
                Thread.sleep(forTimeInterval: 0.05)
                continue
            }
            let count = c.reduced ? reducedCount : normalCount
            if count != currentCount || buffers.count != depth {
                buffers = (0..<depth).compactMap { _ in device.makeBuffer(length: count * 16, options: .storageModePrivate) }
                guard buffers.count == depth else { throw NSError(domain: "WarmUp", code: 1) }
                currentCount = count
                slot = 0
            }
            let begin = ProcessInfo.processInfo.systemUptime
            try autoreleasepool {
                guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else { throw NSError(domain: "WarmUp", code: 2) }
                var iterations = loops
                encoder.setComputePipelineState(pipeline)
                encoder.setBuffer(buffers[slot], offset: 0, index: 0)
                encoder.setBytes(&iterations, length: 4, index: 1)
                encoder.dispatchThreads(MTLSize(width: count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: width, height: 1, depth: 1))
                encoder.endEncoding()
                command.commit()
                // Submit the next short batch before waiting on its predecessor.
                if depth == 2 {
                    if let batch = pending { try finish(batch.command, iterations: batch.loops) }
                    pending = (command, iterations)
                    slot = 1 - slot
                } else {
                    try finish(command, iterations: iterations)
                }
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - begin
            // Duty-cycle waits stay interruptible, even at sub-1% slider values.
            while let current = state.snapshot() {
                if current.gpu <= 0 || current.gpu >= 1 { break }
                let interval = elapsed / max(0.000001, current.gpu)
                let wait = interval - (ProcessInfo.processInfo.systemUptime - begin)
                if wait <= 0 { break }
                Thread.sleep(forTimeInterval: min(0.02, wait))
            }
        }
    } catch {
        state.lock.lock(); state.error = "GPU 计算失败：\(error.localizedDescription)"; state.gpuAvailable = false; state.lock.unlock()
    }
}
