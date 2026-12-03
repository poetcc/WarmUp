import Foundation
import SQLite3
import Darwin

struct EnergyUsageTotal: Equatable {
    var wattSeconds = 0.0
    var seconds = 0.0
    var estimatedSeconds = 0.0

    var wattHours: Double? { seconds > 0 ? wattSeconds / 3600 : nil }
    var averageWatts: Double? { seconds > 0 ? wattSeconds / seconds : nil }
    var estimated: Bool { estimatedSeconds > 0 }

    mutating func add(_ other: Self) {
        wattSeconds += other.wattSeconds
        seconds += other.seconds
        estimatedSeconds += other.estimatedSeconds
    }
}

enum EnergySupply: Int32, CaseIterable, Identifiable {
    case unknown, battery, adapter, hybrid

    var id: Self { self }
    var title: String {
        switch self {
        case .unknown: return "来源未确认"
        case .battery: return "电池供电"
        case .adapter: return "插电"
        case .hybrid: return "插电＋电池辅助"
        }
    }
}

enum EnergySavingMode: Int32 {
    case unknown, off, on
}

struct EnergyUsageTag: Hashable {
    var supply: EnergySupply = .unknown
    var mode: EnergySavingMode = .unknown
}

struct EnergyUsageContext {
    var tag = EnergyUsageTag()
    var batteryShare: Double?

    init() {}

    init(energy: Energy, adapterConnected: Bool?, lowPower: Bool) {
        tag.mode = lowPower ? .on : .off
        switch adapterConnected ?? energy.connected {
        case false?: tag.supply = .battery
        case true?:
            if let pack = energy.pack?.value, pack < -0.25 {
                tag.supply = .hybrid
                if energy.connected != false, energy.balanced, let input = energy.adapter?.value, input > 0 {
                    // Normalize the two measured inputs to the independently recorded system total.
                    batteryShare = -pack / (input - pack)
                }
            } else {
                tag.supply = .adapter
            }
        case nil: break
        }
    }
}

struct EnergyUsageContribution {
    var wattSeconds = 0.0
    var seconds = 0.0
    var splitWattSeconds = 0.0
    var batteryWattSeconds = 0.0

    mutating func add(_ other: Self) {
        wattSeconds += other.wattSeconds
        seconds += other.seconds
        splitWattSeconds += other.splitWattSeconds
        batteryWattSeconds += other.batteryWattSeconds
    }
}

struct EnergyUsageBreakdown {
    var tags: [EnergyUsageTag: EnergyUsageContribution] = [:]

    func supply(_ supply: EnergySupply, total: EnergyUsageTotal) -> Double {
        if supply == .unknown {
            let known = tags.filter { $0.key.supply != .unknown }.values.reduce(0) { $0 + $1.wattSeconds }
            return max(0, total.wattSeconds - known)
        }
        return tags.filter { $0.key.supply == supply }.values.reduce(0) { $0 + $1.wattSeconds }
    }

    func mode(_ mode: EnergySavingMode) -> EnergyUsageContribution {
        tags.reduce(into: EnergyUsageContribution()) { total, entry in
            if entry.key.mode == mode { total.add(entry.value) }
        }
    }

    var verifiedHybrid: EnergyUsageContribution {
        tags.reduce(into: EnergyUsageContribution()) { total, entry in
            if entry.key.supply == .hybrid { total.add(entry.value) }
        }
    }

    mutating func add(_ other: Self) {
        for (tag, value) in other.tags { tags[tag, default: EnergyUsageContribution()].add(value) }
    }
}

struct EnergyUsageAccumulator {
    private struct Reading {
        let power: Watts
        let uptime: Double
        let date: Date
        let context: EnergyUsageContext
    }

    private var previous: Reading?
    private var latestDate: Date?
    private(set) var minutes: [Int64: EnergyUsageTotal] = [:]
    private(set) var breakdowns: [Int64: EnergyUsageBreakdown] = [:]

    static func minute(for date: Date) -> Int64 {
        Int64(floor(date.timeIntervalSince1970 / 60))
    }

    mutating func interrupt() { previous = nil }
    mutating func clearSavedMinutes() {
        minutes.removeAll(keepingCapacity: true)
        breakdowns.removeAll(keepingCapacity: true)
    }

    mutating func record(_ power: Watts?, uptime: Double, date: Date, context: EnergyUsageContext = .init()) {
        guard latestDate.map({ date >= $0 }) ?? true else {
            interrupt()
            return
        }
        latestDate = date
        guard let power, power.value.isFinite, power.value >= 0 else {
            interrupt()
            return
        }
        let prior = previous
        previous = Reading(power: power, uptime: uptime, date: date, context: context)
        guard let prior, prior.power.source == power.source else { return }

        let elapsed = uptime - prior.uptime
        let wallTime = date.timeIntervalSince(prior.date)
        guard elapsed > 0, elapsed <= 8, wallTime > 0, abs(wallTime - elapsed) < 0.75 else { return }

        let previousTag = prior.context.tag
        let currentTag = context.tag
        let tag = EnergyUsageTag(supply: previousTag.supply == currentTag.supply ? currentTag.supply : .unknown,
                                 mode: previousTag.mode == currentTag.mode ? currentTag.mode : .unknown)
        var left = prior.date
        while left < date {
            let minute = Self.minute(for: left)
            let boundary = Date(timeIntervalSince1970: Double(minute + 1) * 60)
            let right = min(date, boundary)
            let start = left.timeIntervalSince(prior.date) / wallTime
            let end = right.timeIntervalSince(prior.date) / wallTime
            let share = end - start
            let mean = prior.power.value + (power.value - prior.power.value) * (start + end) / 2
            let covered = right.timeIntervalSince(left)
            let wattSeconds = mean * elapsed * share
            minutes[minute, default: EnergyUsageTotal()].add(
                EnergyUsageTotal(wattSeconds: wattSeconds, seconds: covered,
                                 estimatedSeconds: prior.power.estimated || power.estimated ? covered : 0)
            )
            if tag.supply != .unknown || tag.mode != .unknown {
                var contribution = EnergyUsageContribution(wattSeconds: wattSeconds, seconds: covered)
                if tag.supply == .hybrid, let startShare = prior.context.batteryShare, let endShare = context.batteryShare {
                    let initial = prior.power.value * startShare
                    let final = power.value * endShare
                    contribution.splitWattSeconds = wattSeconds
                    contribution.batteryWattSeconds = (initial + (final - initial) * (start + end) / 2) * elapsed * share
                }
                breakdowns[minute, default: EnergyUsageBreakdown()].tags[tag, default: EnergyUsageContribution()].add(contribution)
            }
            left = right
        }
    }
}

enum EnergyUsageUnit: String, CaseIterable, Identifiable {
    case day = "按天", hour = "按小时", minute = "按分钟"

    var id: Self { self }
    var component: Calendar.Component {
        switch self {
        case .day: return .day
        case .hour: return .hour
        case .minute: return .minute
        }
    }
    var pageSize: Int {
        switch self {
        case .day: return 30
        case .hour: return 24
        case .minute: return 60
        }
    }
}

struct EnergyUsagePage {
    let intervals: [DateInterval]
    let hasEarlier: Bool

    init(range: DateInterval, unit: EnergyUsageUnit, earlierPages: Int, calendar: Calendar) {
        let component = unit.component
        // Work backwards from the bin containing the last instant in the range.
        let last = calendar.dateInterval(of: component, for: range.end.addingTimeInterval(-0.001))?.start ?? range.end
        var bins: [DateInterval] = []
        if let first = calendar.date(byAdding: component, value: -earlierPages * unit.pageSize, to: last) {
            var cursor = first
            for _ in 0..<unit.pageSize {
                guard let period = calendar.dateInterval(of: component, for: cursor), period.end > range.start else { break }
                let start = max(range.start, period.start)
                let end = min(range.end, period.end)
                if start < end { bins.append(DateInterval(start: start, end: end)) }
                cursor = period.start.addingTimeInterval(-1)
            }
        }
        intervals = bins.reversed()
        hasEarlier = (intervals.first?.start ?? range.start) > range.start
    }
}

struct EnergyUsageSnapshot {
    var total = EnergyUsageTotal()
    var bins: [EnergyUsageTotal]
    var breakdown = EnergyUsageBreakdown()
    var binBreakdowns: [EnergyUsageBreakdown] = []
    var storageAvailable = true
}

// The connection, writer lock and pending samples are confined to the serial queue.
final class EnergyUsageStore: @unchecked Sendable {
    private let queue = DispatchQueue(label: "warmup.energy-history", qos: .utility)
    private var accumulator = EnergyUsageAccumulator()
    private var lastSaveAttempt: Double?
    private var database: OpaquePointer?
    private var writer: Int32?
    private var lastWriterAttempt: Double?
    private let url: URL

    init(url: URL? = nil) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.url = url ?? support
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "local.warmup.mac", isDirectory: true)
            .appendingPathComponent("energy-history.sqlite")
    }

    deinit {
        sqlite3_close(database)
        if let writer { Darwin.close(writer) }
    }

    func record(_ power: Watts?, uptime: Double, date: Date, context: EnergyUsageContext = .init()) {
        queue.async {
            guard self.claimWriter(uptime: uptime) else { return }
            self.accumulator.record(power, uptime: uptime, date: date, context: context)
            if uptime - (self.lastSaveAttempt ?? uptime) >= 300 {
                self.lastSaveAttempt = uptime
                self.save()
            } else if self.lastSaveAttempt == nil {
                self.lastSaveAttempt = uptime
            }
        }
    }

    func interrupt() {
        queue.async {
            self.accumulator.interrupt()
            self.save()
        }
    }

    func finish() { queue.sync { save() } }

    func snapshot(range: DateInterval, bins: [DateInterval]) async -> EnergyUsageSnapshot {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.read(range: range, bins: bins)) }
        }
    }

    private func open() -> OpaquePointer? {
        if let database { return database }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch { return nil }
        var connection: OpaquePointer?
        guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let connection else {
            sqlite3_close(connection)
            return nil
        }
        sqlite3_busy_timeout(connection, 250)
        let create = """
          CREATE TABLE IF NOT EXISTS minute (
            t INTEGER PRIMARY KEY, ws REAL NOT NULL, covered REAL NOT NULL, estimated REAL NOT NULL
          );
          CREATE TABLE IF NOT EXISTS minute_context (
            t INTEGER NOT NULL, supply INTEGER NOT NULL, mode INTEGER NOT NULL,
            ws REAL NOT NULL, covered REAL NOT NULL, split REAL NOT NULL, battery REAL NOT NULL,
            PRIMARY KEY(t, supply, mode)
          );
          """
        guard sqlite3_exec(connection, create, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(connection)
            return nil
        }
        database = connection
        return connection
    }

    private func claimWriter(uptime: Double) -> Bool {
        if writer != nil { return true }
        if let lastWriterAttempt, uptime - lastWriterAttempt < 10 { return false }
        lastWriterAttempt = uptime
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch { return false }
        let descriptor = Darwin.open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return false }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(descriptor)
            return false
        }
        writer = descriptor
        return true
    }

    private func save() {
        let minutes = accumulator.minutes
        guard !minutes.isEmpty, let database = open() else { return }
        var statement: OpaquePointer?
        let sql = """
          INSERT INTO minute(t, ws, covered, estimated) VALUES (?, ?, ?, ?)
          ON CONFLICT(t) DO UPDATE SET ws = ws + excluded.ws,
            covered = covered + excluded.covered, estimated = estimated + excluded.estimated
          """
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_exec(database, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { return }
        for (key, total) in minutes {
            sqlite3_bind_int64(statement, 1, key)
            sqlite3_bind_double(statement, 2, total.wattSeconds)
            sqlite3_bind_double(statement, 3, total.seconds)
            sqlite3_bind_double(statement, 4, total.estimatedSeconds)
            guard sqlite3_step(statement) == SQLITE_DONE else {
                sqlite3_exec(database, "ROLLBACK", nil, nil, nil)
                return
            }
            sqlite3_reset(statement)
        }
        if saveBreakdowns(database), sqlite3_exec(database, "COMMIT", nil, nil, nil) == SQLITE_OK {
            accumulator.clearSavedMinutes()
        } else {
            sqlite3_exec(database, "ROLLBACK", nil, nil, nil)
        }
    }

    private func saveBreakdowns(_ database: OpaquePointer) -> Bool {
        let breakdowns = accumulator.breakdowns
        guard !breakdowns.isEmpty else { return true }
        var statement: OpaquePointer?
        let sql = """
          INSERT INTO minute_context(t, supply, mode, ws, covered, split, battery) VALUES (?, ?, ?, ?, ?, ?, ?)
          ON CONFLICT(t, supply, mode) DO UPDATE SET ws = ws + excluded.ws,
            covered = covered + excluded.covered, split = split + excluded.split, battery = battery + excluded.battery
          """
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(statement) }
        for (minute, breakdown) in breakdowns {
            for (tag, total) in breakdown.tags {
                sqlite3_bind_int64(statement, 1, minute)
                sqlite3_bind_int(statement, 2, tag.supply.rawValue)
                sqlite3_bind_int(statement, 3, tag.mode.rawValue)
                sqlite3_bind_double(statement, 4, total.wattSeconds)
                sqlite3_bind_double(statement, 5, total.seconds)
                sqlite3_bind_double(statement, 6, total.splitWattSeconds)
                sqlite3_bind_double(statement, 7, total.batteryWattSeconds)
                guard sqlite3_step(statement) == SQLITE_DONE else { return false }
                sqlite3_reset(statement)
            }
        }
        return true
    }

    private func read(range: DateInterval, bins: [DateInterval]) -> EnergyUsageSnapshot {
        var result = EnergyUsageSnapshot(bins: Array(repeating: EnergyUsageTotal(), count: bins.count))
        let connection = open()
        let hasTransaction = connection.map { sqlite3_exec($0, "BEGIN", nil, nil, nil) == SQLITE_OK } ?? false
        defer {
            if hasTransaction { sqlite3_exec(connection, "COMMIT", nil, nil, nil) }
        }
        let sql = "SELECT SUM(ws), SUM(covered), SUM(estimated) FROM minute WHERE t >= ? AND t < ?"
        var statement: OpaquePointer?
        if hasTransaction, sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK {
            defer { sqlite3_finalize(statement) }
            func query(_ interval: DateInterval) -> EnergyUsageTotal {
                let limits = Self.minuteBounds(interval)
                sqlite3_bind_int64(statement, 1, limits.lowerBound)
                sqlite3_bind_int64(statement, 2, limits.upperBound)
                defer { sqlite3_reset(statement) }
                guard sqlite3_step(statement) == SQLITE_ROW else {
                    result.storageAvailable = false
                    return EnergyUsageTotal()
                }
                return EnergyUsageTotal(wattSeconds: sqlite3_column_double(statement, 0),
                                        seconds: sqlite3_column_double(statement, 1),
                                        estimatedSeconds: sqlite3_column_double(statement, 2))
            }
            result.total = query(range)
            for index in bins.indices { result.bins[index] = query(bins[index]) }
        } else {
            result.storageAvailable = false
            sqlite3_finalize(statement)
        }

        let requested = Self.minuteBounds(range)
        let visible = bins.map(Self.minuteBounds)
        result.binBreakdowns = Array(repeating: EnergyUsageBreakdown(), count: bins.count)
        if hasTransaction, let connection {
            readBreakdowns(connection, range: requested, bins: visible, result: &result)
        }
        for (minute, total) in accumulator.minutes where requested.contains(minute) {
            result.total.add(total)
            let breakdown = accumulator.breakdowns[minute]
            if let breakdown { result.breakdown.add(breakdown) }
            if let index = visible.firstIndex(where: { $0.contains(minute) }) {
                result.bins[index].add(total)
                if let breakdown { result.binBreakdowns[index].add(breakdown) }
            }
        }
        return result
    }

    private func readBreakdowns(_ database: OpaquePointer, range: Range<Int64>, bins: [Range<Int64>],
                                result: inout EnergyUsageSnapshot) {
        var statement: OpaquePointer?
        let sql = """
          SELECT supply, mode, SUM(ws), SUM(covered), SUM(split), SUM(battery)
          FROM minute_context WHERE t >= ? AND t < ? GROUP BY supply, mode
          """
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            result.storageAvailable = false
            return
        }
        defer { sqlite3_finalize(statement) }
        func query(_ limits: Range<Int64>) -> EnergyUsageBreakdown? {
            sqlite3_bind_int64(statement, 1, limits.lowerBound)
            sqlite3_bind_int64(statement, 2, limits.upperBound)
            defer { sqlite3_reset(statement) }
            var breakdown = EnergyUsageBreakdown()
            var step = sqlite3_step(statement)
            while step == SQLITE_ROW {
                let supply = EnergySupply(rawValue: sqlite3_column_int(statement, 0)) ?? .unknown
                let mode = EnergySavingMode(rawValue: sqlite3_column_int(statement, 1)) ?? .unknown
                breakdown.tags[EnergyUsageTag(supply: supply, mode: mode)] = EnergyUsageContribution(
                    wattSeconds: sqlite3_column_double(statement, 2), seconds: sqlite3_column_double(statement, 3),
                    splitWattSeconds: sqlite3_column_double(statement, 4), batteryWattSeconds: sqlite3_column_double(statement, 5)
                )
                step = sqlite3_step(statement)
            }
            return step == SQLITE_DONE ? breakdown : nil
        }
        if let breakdown = query(range) { result.breakdown = breakdown }
        else { result.storageAvailable = false }
        for index in bins.indices {
            if let breakdown = query(bins[index]) { result.binBreakdowns[index] = breakdown }
            else { result.storageAvailable = false }
        }
    }

    private static func minuteBounds(_ interval: DateInterval) -> Range<Int64> {
        EnergyUsageAccumulator.minute(for: interval.start)..<Int64(ceil(interval.end.timeIntervalSince1970 / 60))
    }
}
