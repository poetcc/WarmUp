import Foundation
import IOKit
import WarmCore

struct CPUCoreReading: Identifiable {
    let id: Int
    let systemIdentifier: String
    let load: Double?
    let frequencyMHz: Double?
    let isIdle: Bool
}

struct CPUCoreGroup: Identifiable {
    let id: Int
    let name: String
    let cores: [CPUCoreReading]
}

private enum CPUCoreKind: String, Comparable {
    case efficiency = "E", middle = "M", performance = "P", superCore = "S"

    var rank: Int {
        switch self {
        case .efficiency: return 0
        case .middle: return 1
        case .performance: return 2
        case .superCore: return 3
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }

    init?(channel: String) {
        guard let range = channel.range(of: "CPU"), range.lowerBound > channel.startIndex,
              channel[range.upperBound...].first?.isNumber == true else { return nil }
        self.init(rawValue: String(channel[channel.index(before: range.lowerBound)]))
    }
}

final class CPUCoreMonitor {
    private struct Tier {
        let id: Int
        let name: String
        let count: Int
    }

    private let tiers = CPUCoreMonitor.readTiers()
    private lazy var logicalKinds = Self.readLogicalKinds()
    private lazy var frequencyTables = Self.readFrequencyTables()
    private var handle = wu_cpu_states_open()
    private var states: [WUCPUCoreState]
    // The scratch buffer is reused. Leave room for channels on multi-die chips.
    init() { states = Array(repeating: WUCPUCoreState(), count: max(32, ProcessInfo.processInfo.processorCount * 2)) }
    deinit { wu_cpu_states_close(handle) }

    func reset() {
        wu_cpu_states_close(handle)
        handle = wu_cpu_states_open()
    }

    func sample(at time: Double, loads: [Double?]) -> [CPUCoreGroup] {
        let count = Int(states.withUnsafeMutableBufferPointer {
            wu_cpu_states_sample(handle, time, $0.baseAddress, Int32($0.count))
        })
        var channels: [CPUCoreKind: [(name: String, state: Int)]] = [:]
        var names: Set<String> = []
        for index in 0..<count {
            let name = withUnsafeBytes(of: states[index].channel) { bytes in
                String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            guard let kind = CPUCoreKind(channel: name), names.insert(name).inserted else { continue }
            channels[kind, default: []].append((name, index))
        }

        // Per-core residency and frequency share the same counter, even when
        // IOReport's core IDs differ from Mach's logical processor numbering.
        let reported = matchedTiers(counts: channels.mapValues(\.count)).map { tier, kind in
            let cores = (channels[kind] ?? []).sorted {
                $0.name.compare($1.name, options: .numeric) == .orderedAscending
            }
            return CPUCoreGroup(id: tier.id, name: tier.name, cores: cores.enumerated().map { offset, core in
                let raw = states[core.state]
                let load = (0...1).contains(raw.active_ratio) ? raw.active_ratio : nil
                return CPUCoreReading(id: offset, systemIdentifier: core.name, load: load,
                                      frequencyMHz: frequency(of: raw, kind: kind), isIdle: load == 0)
            })
        }
        if !reported.isEmpty && reported.count == tiers.count { return reported }
        let fallback = machGroups(loads)
        // Supplement individual verified groups only where the logical topology also identifies them.
        return fallback.map { group in
            reported.first { $0.id == group.id && $0.name == group.name && $0.cores.count == group.cores.count } ?? group
        }
    }

    private func frequency(of state: WUCPUCoreState, kind: CPUCoreKind) -> Double? {
        let count = Int(state.active_count)
        guard count > 0, state.active_ratio > 0 else { return nil }
        let directTable: [Double]?
        switch kind {
        case .efficiency: directTable = frequencyTables[0]
        case .middle: directTable = frequencyTables[1]
        case .performance, .superCore:
            directTable = frequencyTables.keys.max().flatMap { frequencyTables[$0] }
        }
        // Match the full number of active states; a uniquely matching table
        // also handles systems with two tags describing the same lower tier.
        let table: [Double]
        if let directTable, directTable.count == count {
            table = directTable
        } else {
            let candidates = Set(frequencyTables.values.filter { $0.count == count })
            guard candidates.count == 1, let match = candidates.first else { return nil }
            table = match
        }

        return withUnsafeBytes(of: state.active_ticks) { bytes in
            var active = 0.0
            var weighted = 0.0
            for (index, frequency) in table.enumerated() {
                let ticks = Double(bytes.loadUnaligned(fromByteOffset: index * MemoryLayout<UInt64>.stride, as: UInt64.self))
                active += ticks
                weighted += ticks * frequency
            }
            return active > 0 ? weighted / active : nil
        }
    }

    private func machGroups(_ loads: [Double?]) -> [CPUCoreGroup] {
        guard !loads.isEmpty else { return [] }
        let grouped = Dictionary(grouping: loads.indices.compactMap { id in
            logicalKinds[id].map { (kind: $0, id: id) }
        }, by: \.kind)
        func makeGroup(_ id: Int, _ name: String, _ indices: [Int]) -> CPUCoreGroup {
            CPUCoreGroup(id: id, name: name, cores: indices.enumerated().map { offset, index in
                CPUCoreReading(id: offset, systemIdentifier: "逻辑核心 \(index)", load: loads[index],
                               frequencyMHz: nil, isIdle: false)
            })
        }
        var matched = Set<Int>()
        var result = matchedTiers(counts: grouped.mapValues(\.count)).map { tier, kind in
            let indices = (grouped[kind] ?? []).map(\.id)
            matched.formUnion(indices)
            return makeGroup(tier.id, tier.name, indices)
        }
        if result.isEmpty, tiers.count == 1, tiers[0].count == loads.count {
            return [makeGroup(tiers[0].id, tiers[0].name, Array(loads.indices))]
        }
        let unknown = loads.indices.filter { !matched.contains($0) }
        if !unknown.isEmpty { result.append(makeGroup(-1, "CPU 核心", unknown)) }
        return result
    }

    private func matchedTiers(counts: [CPUCoreKind: Int]) -> [(Tier, CPUCoreKind)] {
        let kinds = counts.keys.sorted(by: >)
        if kinds.count == tiers.count && zip(tiers, kinds).allSatisfy({ $0.count == counts[$1] }) {
            return Array(zip(tiers, kinds))
        }

        let knownSuper = tiers.contains { $0.name == "超级核" }
        let separateSuper = counts[.superCore] != nil
        return tiers.compactMap { tier in
            let kind: CPUCoreKind
            switch tier.name {
            case "能效核": kind = .efficiency
            case "性能核": kind = knownSuper && !separateSuper ? .middle : .performance
            case "超级核": kind = separateSuper ? .superCore : .performance
            default: return nil
            }
            return counts[kind] == tier.count ? (tier, kind) : nil
        }
    }

    private static func sysInt(_ key: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout.size(ofValue: value)
        return sysctlbyname(key, &value, &size, nil, 0) == 0 ? Int(value) : nil
    }

    private static func readTiers() -> [Tier] {
        guard let levels = sysInt("hw.nperflevels"), (1...8).contains(levels) else { return [] }
        return (0..<levels).compactMap { level in
            guard let count = sysInt("hw.perflevel\(level).logicalcpu"), count > 0 else { return nil }
            let systemName = ExtendedMonitor.sysString("hw.perflevel\(level).name")
            let name: String
            switch systemName.lowercased() {
            case "super": name = "超级核"
            case "performance": name = "性能核"
            case "efficiency": name = "能效核"
            case "", "未知": name = "核心组 \(level + 1)"
            default: name = systemName
            }
            return Tier(id: level, name: name, count: count)
        }
    }

    private static func readLogicalKinds() -> [Int: CPUCoreKind] {
        let root = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard root != 0 else { return [:] }
        defer { IOObjectRelease(root) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(root, "IODeviceTree", &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }
        var result: [Int: CPUCoreKind] = [:]
        while case let node = IOIteratorNext(iterator), node != 0 {
            defer { IOObjectRelease(node) }
            if let id = ExtendedMonitor.property(node, "logical-cpu-id") as? NSNumber,
               let data = ExtendedMonitor.property(node, "cluster-type") as? Data,
               let byte = data.first, let kind = CPUCoreKind(rawValue: String(UnicodeScalar(byte))) {
                result[id.intValue] = kind
            }
        }
        return result
    }

    private static func readFrequencyTables() -> [UInt8: [Double]] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleARMIODevice"),
                                           &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }
        var candidates: [[UInt8: [Double]]] = []
        while case let node = IOIteratorNext(iterator), node != 0 {
            defer { IOObjectRelease(node) }
            var name = [CChar](repeating: 0, count: 128)
            guard IORegistryEntryGetNameInPlane(node, "IODeviceTree", &name) == KERN_SUCCESS,
                  ["pmgr", "pmgr-child"].contains(String(cString: name)),
                  let clusters = ExtendedMonitor.property(node, "acc-clusters") as? Data,
                  !clusters.isEmpty, clusters.count.isMultiple(of: 8) else { continue }
            var tables: [UInt8: [Double]] = [:]
            for index in stride(from: 0, to: clusters.count, by: 8) {
                let number = clusters[index]
                let kind = clusters[index + 1]
                let key = "voltage-states\(number)-sram"
                if let data = ExtendedMonitor.property(node, key) as? Data, let table = frequencyTable(data) {
                    tables[kind] = table
                }
            }
            if !tables.isEmpty { candidates.append(tables) }
        }
        // Don't report a shared table when dies disagree.
        guard let first = candidates.first, candidates.allSatisfy({ $0 == first }) else { return [:] }
        return first
    }

    private static func frequencyTable(_ data: Data) -> [Double]? {
        guard (16...MemoryLayout<UInt64>.stride * Int(WU_CPU_STATE_LIMIT)).contains(data.count),
              data.count.isMultiple(of: 8) else { return nil }
        return data.withUnsafeBytes { bytes in
            let raw = stride(from: 0, to: data.count, by: 8).map {
                Double(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: UInt32.self)))
            }
            guard let last = raw.last else { return nil }
            // CPU tables use Hz or kHz. Reject ambiguous or implausible tables.
            let divisor = last >= 100_000_000 ? 1_000_000.0 : 1_000.0
            let rates = raw.map { $0 / divisor }
            guard rates.allSatisfy({ (100...10_000).contains($0) }),
                  zip(rates, rates.dropFirst()).allSatisfy({ $0 < $1 }) else { return nil }
            return rates
        }
    }
}
