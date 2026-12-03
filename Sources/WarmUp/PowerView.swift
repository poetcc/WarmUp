import SwiftUI

struct FlowEdge: Equatable {
  enum Node { case adapter, mac, pack }
  var from: Node, to: Node, power: Double
}
extension Energy {
  var edges: [FlowEdge] {
    var result: [FlowEdge] = []
    if let b = pack?.value, b < -0.25 {
      result.append(FlowEdge(from: .pack, to: .mac, power: -b))
    }
    guard connected == true else { return result }
    if let b = pack?.value, b > 0.25 {
      result.append(FlowEdge(from: .adapter, to: .pack, power: b))
    }
    if balanced, let a = adapter?.value, let b = pack?.value, let s = system?.value {
      let contribution = min(s, max(0, a - max(0, b)))
      if contribution > 0.05 {
        result.append(FlowEdge(from: .adapter, to: .mac, power: contribution))
      }
    }
    if !balanced, let s = system?.value, let b = pack?.value, abs(b) <= 0.25, s > 0 {
      result.append(FlowEdge(from: .adapter, to: .mac, power: s))
    }
    return result
  }
}
struct FlowDiagram: View {
  @Environment(\.dashboardDensity) private var density
  var energy: Energy
  var compact = false
  var battery: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var visible = true
  var body: some View {
    let edges = energy.edges
    let showsAdapter = energy.connected == true || energy.rated != nil || edges.contains { $0.from == .adapter }
    let showsBattery = battery && energy.pack != nil
    let hasThreeNodes = showsAdapter && showsBattery
    GeometryReader { geo in
      let size = geo.size
      let nodeWidth = density.points(compact ? 98 : 114)
      let left = nodeWidth / 2 + 2
      let right = size.width - left
      let a = CGPoint(x: left, y: size.height * (hasThreeNodes ? (compact ? 0.22 : 0.28) : 0.5))
      let b = CGPoint(x: hasThreeNodes && !compact ? size.width * 0.5 : left,
                      y: size.height * (hasThreeNodes ? 0.79 : 0.5))
      let m = CGPoint(x: showsAdapter || showsBattery ? right : size.width * 0.5,
                      y: size.height * (hasThreeNodes ? (compact ? 0.49 : 0.28) : 0.5))
      ZStack {
        TimelineView(
          .animation(minimumInterval: 1 / 12, paused: reduceMotion || edges.isEmpty || !visible)
        ) { tick in
          Canvas { ctx, _ in
            for edge in edges {
              let start = edge.from == .adapter ? a : b
              let end = edge.to == .mac ? m : b
              let vertical = abs(end.x - start.x) < 2
              let p = CGPoint(
                x: start.x + (vertical ? 0 : nodeWidth * 0.42), y: start.y + (vertical ? 20 : 0))
              let q = CGPoint(
                x: end.x - (vertical ? 0 : nodeWidth * 0.42), y: end.y - (vertical ? 20 : 0))
              let mid = (p.x + q.x) / 2
              var curve = Path()
              curve.move(to: p)
              curve.addCurve(
                to: q, control1: CGPoint(x: mid, y: p.y), control2: CGPoint(x: mid, y: q.y))
              let color = edge.to == .pack ? mint : edge.from == .pack ? lilac : ember
              let width = max(
                2,
                min(
                  compact ? 13 : 23,
                  CGFloat(edge.power / max(1, edges.map(\.power).max() ?? 1)) * (compact ? 12 : 22))
              )
              ctx.stroke(
                curve, with: .color(color.opacity(0.4)),
                style: StrokeStyle(lineWidth: width, lineCap: .round))
              let phase =
                reduceMotion
                ? 0
                : -tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 16
              ctx.stroke(
                curve, with: .color(color),
                style: StrokeStyle(
                  lineWidth: 1.7, lineCap: .round, dash: [2, 14], dashPhase: phase))
            }
          }
        }
        if showsAdapter {
          node("适配器", energy.rated.map { fmt($0, "W", digits: 0) }, "powerplug", ember, nodeWidth)
            .help("适配器的标称功率")
            .position(a)
        }
        node("Mac 系统", energy.system?.text, "desktopcomputer", ember, nodeWidth).position(m)
        if showsBattery {
          node(
            "电池", energy.pack.map { ($0.estimated ? "≈ " : "") + fmt(abs($0.value), "W") }, "battery.75percent",
            energy.pack?.value ?? 0 < 0 ? lilac : mint, nodeWidth
          ).position(b)
        }
      }
    }.frame(height: density.points(hasThreeNodes ? (compact ? 126 : 174) : (compact ? 68 : 92)))
      .onAppear { visible = true }.onDisappear { visible = false }
      .accessibilityElement(children: .combine)
  }
  private func node(
    _ title: String, _ value: String?, _ icon: String, _ color: Color, _ width: CGFloat
  ) -> some View {
    VStack(spacing: 4) {
      Label(title, systemImage: icon).font(density.font(compact ? .caption : .caption2)).foregroundStyle(color)
      if let value {
        Text(value).font(density.font(size: compact ? 17 : 20, weight: .semibold, design: .rounded))
          .monospacedDigit().foregroundStyle(Color(white: 0.97))
      }
    }.frame(width: width).padding(.vertical, 8).background(
      charcoal, in: RoundedRectangle(cornerRadius: 10))
      .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color(white: 0.34), lineWidth: 1) }
  }
}
struct PowerPage: View {
  @Environment(\.dashboardDensity) private var density
  @ObservedObject var model: AppModel
  @State private var span = 60
  var body: some View {
    let e = model.sample.energy
    let points = model.history.recent(Double(span))
    let hardwareRows = ["CPU", "GPU", "内存", "显示引擎", "神经网络引擎"].compactMap { name in
      e.rails[name].map { (name, $0.text) }
    }
    let sessionRows = comparisonRows(model.comparison)
    VStack(alignment: .leading, spacing: 15) {
      VStack(alignment: .leading, spacing: 5) {
        HStack {
          Text("Power Flow").font(density.font(.headline))
          Spacer()
          Text(e.pack == nil ? (model.sample.pluggedIn ? "外部供电" : "电池供电") : e.state)
            .font(density.font(.caption)).foregroundStyle(mint)
        }
        FlowDiagram(energy: e, battery: model.sample.batteryPresent)
        if e.balanced {
          Text(e.shares).font(density.font(.caption).monospacedDigit()).foregroundStyle(.secondary)
        }
      }.insetPanel()
      if e.system != nil || points.contains(where: { $0.watts != nil }) {
        HStack {
          Text("整机功耗").font(density.font(.headline))
          Spacer()
          RangePicker(span: $span)
        }
        HStack {
          if let system = e.system {
            VStack(alignment: .leading) {
              Text(system.text).font(density.font(.title).bold())
              Text(system.source).font(density.font(.caption2)).foregroundStyle(.secondary)
            }
          }
          Trend(points: points, key: \.watts, color: ember, window: Double(span)).frame(height: density.points(50))
        }
      }
      EnergyUsagePanel(store: model.energyUsage)
      if !hardwareRows.isEmpty {
        Text("硬件功耗").font(density.font(.headline))
        InfoRows(rows: hardwareRows)
      }
      if !sessionRows.isEmpty {
        Text("本轮暖机与保温").font(density.font(.headline))
        InfoRows(rows: sessionRows)
        Text("整机功耗包含其他应用的负载。").font(density.font(.caption)).foregroundStyle(.secondary)
      }
    }
  }

  private func comparisonRows(_ comparison: EnergyComparison) -> [(String, String)] {
    let difference = comparison.changed ? nil : comparison.before.flatMap { before in
      comparison.during.value.map { $0 - before }
    }
    let values = [
      ("开始前 · 最近 30 秒", comparison.before), ("运行中 · 平均", comparison.during.value),
      ("平均变化", difference), ("停止后 · 前 30 秒平均", comparison.after.value),
    ]
    var rows = values.compactMap { label, watts in watts.map { (label, fmt($0, "W")) } }
    if comparison.assisted { rows.append(("运行期间电池辅助供电", "已观察到")) }
    return rows
  }
}
