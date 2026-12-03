import Charts
import SwiftUI

struct EnergyUsagePanel: View {
    private enum RangeOption: String, CaseIterable, Identifiable {
        case today = "今天", yesterday = "昨天", week = "近 7 天", custom = "自选"
        var id: Self { self }
    }

    private struct Selection: Equatable {
        var option = RangeOption.today
        var unit = EnergyUsageUnit.hour
        var start = Calendar.current.date(byAdding: .hour, value: -1, to: Date()) ?? Date()
        var end = Date()
        var earlier = 0

        func range(at now: Date, calendar: Calendar) -> DateInterval? {
            let today = calendar.startOfDay(for: now)
            let startDate: Date?
            let endDate: Date
            switch option {
            case .today:
                startDate = today
                endDate = now
            case .yesterday:
                startDate = calendar.date(byAdding: .day, value: -1, to: today)
                endDate = today
            case .week:
                startDate = calendar.date(byAdding: .day, value: -6, to: today)
                endDate = now
            case .custom:
                startDate = calendar.dateInterval(of: .minute, for: start)?.start
                endDate = min(now, calendar.dateInterval(of: .minute, for: end)?.start ?? end)
            }
            guard let startDate, startDate < endDate else { return nil }
            return DateInterval(start: startDate, end: endDate)
        }
    }

    private struct Result {
        let range: DateInterval
        let page: EnergyUsagePage
        let data: EnergyUsageSnapshot
    }

    let store: EnergyUsageStore
    @Environment(\.dashboardDensity) private var density
    @Environment(\.calendar) private var calendar
    @State private var selection = Selection()
    @State private var result: Result?
    @State private var selectedBin: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("耗电量统计", systemImage: "chart.bar")
                    .font(density.font(.headline))
                Spacer()
                Picker("统计范围", selection: $selection.option) {
                    ForEach(RangeOption.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: density.points(240))
            }

            if selection.option == .custom {
                HStack {
                    DatePicker("开始", selection: $selection.start, in: ...Date(),
                               displayedComponents: [.date, .hourAndMinute])
                    Spacer(minLength: 8)
                    DatePicker("结束", selection: $selection.end, in: ...Date(),
                               displayedComponents: [.date, .hourAndMinute])
                }
                .font(density.font(.caption))
            }

            if let result {
                summary(result)
                chart(result)
                contextLegend
                pageControls(result)
                if !result.data.storageAvailable {
                    Text("本机历史暂不可读，当前显示内存中的记录。")
                        .font(density.font(.caption)).foregroundStyle(.secondary)
                }
            } else if selection.range(at: Date(), calendar: calendar) == nil {
                Text("请选择早于结束的开始时间。")
                    .font(density.font(.callout)).foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }

            Text("按整机功耗累计。缺测时段以灰点标示，估算读数带 ≈。")
                .font(density.font(.caption2)).foregroundStyle(.secondary)
        }
        .insetPanel()
        .onChange(of: selection.option) { _, _ in resetPage() }
        .onChange(of: selection.unit) { _, _ in resetPage() }
        .onChange(of: selection.start) { _, _ in resetPage() }
        .onChange(of: selection.end) { _, _ in resetPage() }
        .task(id: selection) { await refresh(selection) }
    }

    private func resetPage() {
        selection.earlier = 0
        selectedBin = nil
    }

    private func refresh(_ request: Selection) async {
        while !Task.isCancelled {
            guard let range = request.range(at: Date(), calendar: calendar) else {
                result = nil
                return
            }
            let page = EnergyUsagePage(range: range, unit: request.unit, earlierPages: request.earlier, calendar: calendar)
            let snapshot = await store.snapshot(range: range, bins: page.intervals)
            guard !Task.isCancelled else { return }
            result = Result(range: range, page: page, data: snapshot)
            try? await Task.sleep(for: .seconds(10))
        }
    }

    private func summary(_ result: Result) -> some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 3) {
                Text(selection.option == .today ? "今日记录" : "区间记录")
                    .font(density.font(.caption)).foregroundStyle(.secondary)
                Text(energyText(result.data.total))
                    .font(density.font(size: 31, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(ember)
                Text(coverage(result.data.total, duration: result.range.duration))
                    .font(density.font(.caption2)).foregroundStyle(.secondary)
            }
            Spacer()
            Picker("柱图粒度", selection: $selection.unit) {
                ForEach(EnergyUsageUnit.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: density.points(205))
        }
    }

    private func chart(_ result: Result) -> some View {
        let bins = result.page.intervals
        let tickStride = max(1, (bins.count + 5) / 6)
        let axisValues = stride(from: 0, to: bins.count, by: tickStride).map { Double($0) }
        let maxWh = max(0.001, result.data.bins.compactMap(\.wattHours).max() ?? 0)
        let picked = selectedBin.map { Int($0.rounded()) }.flatMap { bins.indices.contains($0) ? $0 : nil }

        return VStack(alignment: .leading, spacing: 6) {
            Chart(bins.indices, id: \.self) { index in
                let value = result.data.bins[index]
                let breakdown = result.data.binBreakdowns[index]
                let bin = Double(index)
                if let wh = value.wattHours, wh > 0 {
                    ForEach(supplySegments(value, breakdown: breakdown)) { segment in
                        RectangleMark(xStart: .value("开始", bin - 0.35), xEnd: .value("结束", bin + 0.35),
                                      yStart: .value("起点", segment.start), yEnd: .value("Wh", segment.end))
                            .foregroundStyle(supplyColor(segment.supply).opacity(
                                picked == nil || picked == index ? (value.estimated ? 0.65 : 0.95) : 0.3))
                            .accessibilityLabel(timestamp(bins[index].start) + " " + segment.supply.title)
                            .accessibilityValue(formatWh(segment.end - segment.start))
                    }
                    if breakdown.mode(.on).seconds > 0 {
                        PointMark(x: .value("时段", bin), y: .value("Wh", wh + maxWh * 0.05))
                            .symbolSize(14)
                            .foregroundStyle(Color.green)
                            .accessibilityLabel(timestamp(bins[index].start) + " 低电量模式")
                    }
                } else {
                    PointMark(x: .value("时段", bin), y: .value("Wh", maxWh * 0.013))
                        .symbolSize(9)
                        .foregroundStyle((value.wattHours == nil ? Color.gray : ember).opacity(picked == index ? 1 : 0.62))
                        .accessibilityLabel(timestamp(bins[index].start))
                        .accessibilityValue(value.wattHours == nil ? "缺测" : energyText(value))
                }
            }
            .chartXScale(domain: -0.5...max(0.5, Double(bins.count) - 0.5))
            .chartYScale(domain: 0...(maxWh * 1.12))
            .chartXAxis {
                AxisMarks(values: axisValues) { value in
                    AxisGridLine()
                    if let label = value.as(Double.self), bins.indices.contains(Int(label)) {
                        AxisValueLabel(axisLabel(bins[Int(label)].start))
                    }
                }
            }
            .chartYAxisLabel("Wh")
            .chartXSelection(value: $selectedBin)
            .frame(height: density.points(158))

            if let picked {
                let bin = bins[picked]
                let total = result.data.bins[picked]
                Text(timestamp(bin.start) + " – " + timestamp(bin.end) + "   ·   " + energyText(total)
                     + (total.averageWatts.map { String(format: "   ·   平均 %.1f W", $0) } ?? "")
                     + "   ·   " + coverage(total, duration: bin.duration))
                    .font(density.font(.caption)).monospacedDigit().foregroundStyle(.secondary)
                contextDetails(total, breakdown: result.data.binBreakdowns[picked])
            } else if result.data.total.wattHours == nil {
                Text("这个区间还没有有效的耗电记录。")
                    .font(density.font(.caption)).foregroundStyle(.secondary)
            } else {
                contextDetails(result.data.total, breakdown: result.data.breakdown)
            }
        }
    }

    private struct SupplySegment: Identifiable {
        let supply: EnergySupply
        let start: Double
        let end: Double
        var id: EnergySupply { supply }
    }

    private let supplies: [EnergySupply] = [.adapter, .battery, .hybrid, .unknown]

    private func supplySegments(_ total: EnergyUsageTotal, breakdown: EnergyUsageBreakdown) -> [SupplySegment] {
        var height = 0.0
        return supplies.compactMap { supply in
            let wh = breakdown.supply(supply, total: total) / 3600
            guard wh > 0.00000001 else { return nil }
            defer { height += wh }
            return SupplySegment(supply: supply, start: height, end: height + wh)
        }
    }

    private var contextLegend: some View {
        HStack(spacing: 9) {
            ForEach(supplies) { supply in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2).fill(supplyColor(supply)).frame(width: 7, height: 7)
                    Text(supply.title)
                }
            }
            HStack(spacing: 4) {
                Circle().fill(.green).frame(width: 5, height: 5)
                Text("低电量模式")
            }
        }
        .font(density.font(.caption2))
        .foregroundStyle(.secondary)
    }

    private func supplyColor(_ supply: EnergySupply) -> Color {
        switch supply {
        case .unknown: return Color(white: 0.51)
        case .battery: return mint
        case .adapter: return ember
        case .hybrid: return lilac
        }
    }

    @ViewBuilder private func contextDetails(_ total: EnergyUsageTotal, breakdown: EnergyUsageBreakdown) -> some View {
        if total.seconds > 0 {
            let supplyLabels = supplies.compactMap { supply -> String? in
                let ws = breakdown.supply(supply, total: total)
                return ws > 0.001 ? supply.title + " " + formatWh(ws / 3600) : nil
            }
            let low = breakdown.mode(.on)
            let off = breakdown.mode(.off)
            let unrecorded = max(0, total.wattSeconds - low.wattSeconds - off.wattSeconds)
            let hybrid = breakdown.verifiedHybrid
            let modeLabels = [
                low.seconds > 0 ? "低电量模式 " + formatWh(low.wattSeconds / 3600) : nil,
                off.seconds > 0 ? "低电量关闭 " + formatWh(off.wattSeconds / 3600) : nil,
                unrecorded > 0.001 ? "模式未记录 " + formatWh(unrecorded / 3600) : nil
            ].compactMap { $0 }
            VStack(alignment: .leading, spacing: 4) {
                if !supplyLabels.isEmpty { Text(supplyLabels.joined(separator: "   ·   ")) }
                if !modeLabels.isEmpty { Text(modeLabels.joined(separator: "   ·   ")) }
                if hybrid.splitWattSeconds > 0 {
                    Text("辅助供电拆分  适配器 ≈ " + formatWh((hybrid.splitWattSeconds - hybrid.batteryWattSeconds) / 3600)
                         + "   ·   电池 ≈ " + formatWh(hybrid.batteryWattSeconds / 3600))
                }
                if hybrid.wattSeconds - hybrid.splitWattSeconds > 0.001 {
                    Text("辅助供电占比未确认 " + formatWh((hybrid.wattSeconds - hybrid.splitWattSeconds) / 3600))
                }
            }
            .font(density.font(.caption2)).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private func pageControls(_ result: Result) -> some View {
        HStack(spacing: 8) {
            if let first = result.page.intervals.first, let last = result.page.intervals.last {
                Text(timestamp(first.start) + " – " + timestamp(last.end))
                    .font(density.font(.caption2)).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            Button {
                selectedBin = nil
                selection.earlier += 1
            } label: { Image(systemName: "chevron.left") }
                .disabled(!result.page.hasEarlier).help("查看更早时段").accessibilityLabel("查看更早时段")
            Button {
                selectedBin = nil
                selection.earlier -= 1
            } label: { Image(systemName: "chevron.right") }
                .disabled(selection.earlier == 0).help("查看更新时段").accessibilityLabel("查看更新时段")
        }
        .controlSize(.small)
    }

    private func energyText(_ total: EnergyUsageTotal) -> String {
        guard let wh = total.wattHours else { return "— Wh" }
        return (total.estimated ? "≈ " : "") + formatWh(wh)
    }

    private func formatWh(_ value: Double) -> String { String(format: value < 0.1 ? "%.3f Wh" : "%.2f Wh", value) }

    private func coverage(_ total: EnergyUsageTotal, duration: TimeInterval) -> String {
        guard total.seconds > 0 else { return "缺测" }
        let percent = min(100, Int((total.seconds / max(duration, 1) * 100).rounded()))
        let seconds = Int(total.seconds.rounded())
        let time = seconds >= 60 ? "\(seconds / 60) 分 \(seconds % 60) 秒" : "\(seconds) 秒"
        return "有效记录 \(time) · \(percent)%"
    }

    private func axisLabel(_ date: Date) -> String {
        selection.unit == .day
            ? date.formatted(.dateTime.month(.defaultDigits).day())
            : date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    private func timestamp(_ date: Date) -> String {
        date.formatted(.dateTime.month(.defaultDigits).day().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }
}
