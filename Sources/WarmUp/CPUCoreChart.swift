import SwiftUI

struct CPUCoreChart: View {
    @Environment(\.dashboardDensity) private var density
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let groups: [CPUCoreGroup]

    private struct Column: Identifiable {
        let group: CPUCoreGroup
        let core: CPUCoreReading
        var id: String { "\(group.id):\(core.id)" }
    }

    var body: some View {
        let columns = groups.flatMap { group in group.cores.map { Column(group: group, core: $0) } }
        VStack(alignment: .leading, spacing: density.points(12)) {
            HStack {
                Text("处理器核心").font(density.font(.headline))
                Spacer()
                Text("占用率 · 活跃平均频率").font(density.font(.caption)).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: density.points(12)) {
                HStack(spacing: 13) {
                    ForEach(groups) { group in
                        HStack(spacing: 5) {
                            Circle().fill(tone(for: group)).frame(width: 6, height: 6)
                            Text("\(group.name) · \(group.cores.count)").lineLimit(1)
                        }
                    }
                }
                .font(density.font(.caption))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: density.points(46)), spacing: 6)],
                          spacing: density.points(12)) {
                    ForEach(columns) { column in
                        coreColumn(column.core, group: column.group, color: tone(for: column.group))
                    }
                }
            }
            .padding(density.points(12))
            .background(card, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func coreColumn(_ core: CPUCoreReading, group: CPUCoreGroup, color: Color) -> some View {
        let load = core.load.map { $0 > 0 && $0 < 0.01 ? "<1%" : percent($0) } ?? "—"
        let frequency = core.frequencyMHz.map { String(format: "%.2f GHz", $0 / 1000) }
            ?? (core.isIdle ? "空闲" : "—")

        return VStack(spacing: density.points(4)) {
            Text(load).font(density.font(.caption).weight(.semibold)).foregroundStyle(color)
            GeometryReader { geometry in
                RoundedRectangle(cornerRadius: 3)
                    .fill(color.opacity(0.12))
                    .overlay(alignment: .bottom) {
                        if let load = core.load, load > 0 {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(color.gradient)
                                .frame(height: geometry.size.height * load)
                        }
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: core.load)
            }
            .frame(width: density.points(20), height: density.points(49))
            Text(coreLabel(core, group: group)).foregroundStyle(.secondary)
            Text(frequency)
                .font(density.font(size: 9.5, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .font(density.font(.caption2))
        .monospacedDigit()
        .frame(maxWidth: .infinity)
        .help(core.systemIdentifier)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(group.name) \(core.id + 1)")
        .accessibilityValue("占用 \(load)，\(frequency == "—" ? "频率不可用" : frequency)")
    }

    private func coreLabel(_ core: CPUCoreReading, group: CPUCoreGroup) -> String {
        switch group.name {
        case "超级核": return "S\(core.id + 1)"
        case "性能核": return "P\(core.id + 1)"
        case "能效核": return "E\(core.id + 1)"
        default: return "核 \(core.id + 1)"
        }
    }

    private func tone(for group: CPUCoreGroup) -> Color {
        switch group.name {
        case "超级核": return ember
        case "性能核": return mint
        case "能效核": return lilac
        default:
            let additional: [Color] = [.blue, .yellow, .pink]
            return group.id < 0 ? .secondary : additional[group.id % additional.count]
        }
    }
}
