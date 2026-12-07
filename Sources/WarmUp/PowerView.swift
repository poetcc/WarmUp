import SwiftUI

struct FlowEdge: Equatable {
  enum Node { case adapter, mac, pack, unknownSource }
  let from: Node
  let to: Node
  let power: Double?
  var estimated = false
}

extension Energy {
  var assistedAdapterSupply: FlowEdge? {
    guard batteryAssisted, let pack else { return nil }
    if let adapter {
      return FlowEdge(from: .adapter, to: .mac, power: adapter.value > 0.05 ? adapter.value : nil,
                      estimated: adapter.estimated)
    }
    // The residual is inferred from a separate system meter and the battery terminal.
    let residual = system.map { $0.value + pack.value }.flatMap { (0.25...400).contains($0) ? $0 : nil }
    return FlowEdge(from: .adapter, to: .mac, power: residual, estimated: residual != nil)
  }

  var assistedFlowNote: String? {
    guard let input = assistedAdapterSupply else { return nil }
    if input.power == nil { return "适配器贡献待确认" }
    if adapter == nil { return "适配器按整机功耗减去电池放电估算" }
    if system == nil { return "整机功耗暂不可读" }
    if !balanced { return "两路输入与整机读数暂未对齐" }
    return nil
  }

  var edges: [FlowEdge] {
    var result: [FlowEdge] = []
    if let pack, pack.value < -0.25 {
      result.append(FlowEdge(from: .pack, to: .mac, power: -pack.value, estimated: pack.estimated))
    }
    if let assistedAdapterSupply {
      result.append(assistedAdapterSupply)
      return result
    }
    switch connected {
    case true?:
      if let pack, pack.value > 0.25 {
        result.append(FlowEdge(from: .adapter, to: .pack, power: pack.value, estimated: pack.estimated))
      }
      result.append(adapterSystemSupply)
    case false? where result.isEmpty:
      result.append(FlowEdge(from: .pack, to: .mac, power: nil))
    case nil where result.isEmpty && system != nil:
      result.append(FlowEdge(from: .unknownSource, to: .mac, power: nil))
    default:
      break
    }
    return result
  }

  private var adapterSystemSupply: FlowEdge {
    let unknown = FlowEdge(from: .adapter, to: .mac, power: nil)
    guard let pack else { return unknown }
    if let adapter {
      let available = adapter.value - max(0, pack.value)
      let contribution = balanced ? min(system?.value ?? available, available) : available
      guard contribution > 0.05 else { return unknown }
      return FlowEdge(from: .adapter, to: .mac, power: contribution,
                      estimated: !balanced || adapter.estimated || pack.estimated || system?.estimated == true)
    }
    guard let system, system.value > 0 else { return unknown }
    return FlowEdge(from: .adapter, to: .mac, power: system.value, estimated: true)
  }

  var flowNote: String? {
    if batteryAssisted { return assistedFlowNote }
    guard let edge = edges.first(where: { $0.to == .mac }) else { return nil }
    switch edge.from {
    case .adapter:
      if edge.power == nil { return "适配器向 Mac 供电的瓦数待确认" }
      if edge.estimated && adapter == nil { return "适配器向 Mac 供电按整机功耗估算" }
      if system == nil { return "整机功耗暂不可读" }
      if !balanced { return "输入与整机读数暂未对齐" }
    case .pack where edge.power == nil:
      return "电池放电功率待确认"
    default:
      break
    }
    return nil
  }
}

extension SystemSample {
  var flowEnergy: Energy {
    var energy = self.energy
    energy.connected = energy.connected ?? powerAdapterConnected
    return energy
  }
}

enum FlowBandScale {
  static let guideWidth: CGFloat = 1.5

  // Fixed wattage scale per layout. Compression keeps high loads in the available space.
  static func width(for watts: Double, compact: Bool) -> CGFloat {
    let pointsPerWatt = compact ? 0.22 : 0.30
    let headroom = compact ? 9.0 : 12.0
    let linear = min(watts, 60)
    let excess = watts - linear
    return CGFloat(1.25 + pointsPerWatt * linear + headroom * excess / (excess + headroom / pointsPerWatt))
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
    Group {
      if edges.isEmpty {
        Text("暂无可用功率流读数").font(density.font(.caption)).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        diagram(edges)
      }
    }
    .frame(height: compact ? nil : density.points(174))
  }

  private func diagram(_ edges: [FlowEdge]) -> some View {
    let adapterSupply = energy.assistedAdapterSupply
    let hybrid = adapterSupply != nil
    let showsUnknown = edges.contains { $0.from == .unknownSource }
    let showsAdapter = edges.contains { $0.from == .adapter }
    let showsBattery = edges.contains { $0.from == .pack || $0.to == .pack }
      || (showsAdapter && battery && energy.pack != nil)
    let batteryReading = energy.connected == false && (energy.pack?.value ?? 0) >= -0.25
      ? nil : energy.pack
    let hasThreeNodes = showsAdapter && showsBattery
    return GeometryReader { geo in
      let size = geo.size
      let nodeWidth = density.points(compact ? 102 : 126)
      let left = nodeWidth / 2 + 2
      let right = size.width - left
      let adapter = CGPoint(x: left, y: size.height * (hasThreeNodes ? 0.23 : 0.5))
      let pack = CGPoint(x: hasThreeNodes && !hybrid && !compact ? size.width / 2 : left,
                         y: size.height * (hasThreeNodes ? 0.77 : 0.5))
      let mac = CGPoint(x: right,
                        y: size.height * (hasThreeNodes && !hybrid && !compact ? 0.23 : 0.5))
      ZStack {
        TimelineView(
          .animation(minimumInterval: 1 / 12,
                     paused: reduceMotion || !edges.contains { $0.power != nil } || !visible)
        ) { tick in
          Canvas { ctx, _ in
            let phase = reduceMotion ? 0 : -tick.date.timeIntervalSinceReferenceDate
              .truncatingRemainder(dividingBy: 1) * 16
            if let adapterSupply, let batterySupply = edges.first(where: { $0.from == .pack }) {
              drawMerge(ctx, adapter: adapter, pack: pack, mac: mac, nodeWidth: nodeWidth,
                        adapterSupply: adapterSupply, batterySupply: batterySupply, phase: phase)
            } else {
              for edge in edges {
                let start = edge.from == .pack ? pack : adapter
                let end = edge.to == .mac ? mac : pack
                let vertical = abs(end.x - start.x) < 2
                let p = CGPoint(x: start.x + (vertical ? 0 : nodeWidth / 2 - 1),
                                y: start.y + (vertical ? 22 : 0))
                let q = CGPoint(x: end.x - (vertical ? 0 : nodeWidth / 2 - 1),
                                y: end.y - (vertical ? 22 : 0))
                let color = edge.to == .pack ? mint : edge.from == .pack ? lilac : ember
                draw(ctx, path: curve(from: p, to: q), edge: edge, color: color, width: width(for: edge), phase: phase)
              }
            }
          }
        }
        if showsAdapter {
          if let adapterSupply {
            let title = adapterSupply.power == nil ? "适配器" : adapterSupply.estimated ? "适配器贡献" : "适配器输入"
            let value = adapterSupply.power.map { (adapterSupply.estimated ? "≈ " : "") + fmt($0, "W") }
            let source = adapterSupply.estimated ? "按整机功耗减去电池放电估算" : "适配器直流输入"
            let nameplate = energy.rated.map { " · 标称 " + fmt($0, "W", digits: 0) } ?? ""
            node(title, value, "powerplug", ember, nodeWidth)
              .help(source + nameplate)
              .position(adapter)
          } else {
            node("适配器", energy.rated.map { fmt($0, "W", digits: 0) } ?? energy.adapter?.text,
                 "powerplug", ember, nodeWidth)
              .help(energy.rated != nil ? "适配器的标称功率" : "适配器直流输入")
              .position(adapter)
          }
        }
        if showsUnknown {
          node("来源待确认", nil, "questionmark.circle", .secondary, nodeWidth).position(adapter)
        }
        node("Mac 系统", energy.system?.text, "desktopcomputer", ember, nodeWidth,
             minimumHeight: density.points(compact ? 50 : 64)).position(mac)
        if showsBattery {
          node("电池", batteryReading.map { ($0.estimated ? "≈ " : "") + fmt(abs($0.value), "W") },
               "battery.75percent", (batteryReading?.value ?? 0) > 0 ? mint : lilac, nodeWidth).position(pack)
        }
      }
    }
    .frame(height: compact ? density.points(hasThreeNodes ? 126 : 68) : nil)
    .onAppear { visible = true }.onDisappear { visible = false }
    .accessibilityElement(children: .combine)
  }

  private func drawMerge(
    _ context: GraphicsContext, adapter: CGPoint, pack: CGPoint, mac: CGPoint, nodeWidth: CGFloat,
    adapterSupply: FlowEdge, batterySupply: FlowEdge, phase: Double
  ) {
    let startX = adapter.x + nodeWidth / 2 - 1
    let endX = mac.x - nodeWidth / 2 + 1
    let joinX = startX + (endX - startX) * 0.68
    let adapterWidth = width(for: adapterSupply)
    let batteryWidth = width(for: batterySupply)
    let guideGap: CGFloat = adapterSupply.power == nil ? 2 : 0
    let adapterY = mac.y - (batteryWidth + guideGap) / 2
    let batteryY = mac.y + (adapterWidth + guideGap) / 2
    let top = CGPoint(x: joinX, y: adapterY)
    let bottom = CGPoint(x: joinX, y: batteryY)
    var inputPath = curve(from: CGPoint(x: startX, y: adapter.y), to: top)
    var batteryPath = curve(from: CGPoint(x: startX, y: pack.y), to: bottom)
    inputPath.addLine(to: CGPoint(x: endX, y: adapterY))
    batteryPath.addLine(to: CGPoint(x: endX, y: batteryY))
    draw(context, path: inputPath, edge: adapterSupply, color: ember, width: adapterWidth,
         phase: phase, lineCap: .butt)
    draw(context, path: batteryPath, edge: batterySupply, color: lilac, width: batteryWidth,
         phase: phase, lineCap: .butt)
  }

  private func width(for edge: FlowEdge) -> CGFloat {
    edge.power.map { FlowBandScale.width(for: $0, compact: compact) * density.scale }
      ?? FlowBandScale.guideWidth
  }

  private func curve(from start: CGPoint, to end: CGPoint) -> Path {
    let middle = (start.x + end.x) / 2
    return Path { path in
      path.move(to: start)
      path.addCurve(to: end, control1: CGPoint(x: middle, y: start.y),
                    control2: CGPoint(x: middle, y: end.y))
    }
  }

  private func draw(
    _ context: GraphicsContext, path: Path, edge: FlowEdge, color: Color, width: CGFloat,
    phase: Double, lineCap: CGLineCap = .round
  ) {
    if edge.power == nil {
      context.stroke(path, with: .color(.secondary),
                     style: StrokeStyle(lineWidth: FlowBandScale.guideWidth, lineCap: .round, dash: [3, 5]))
      return
    }
    context.stroke(path, with: .color(color.opacity(edge.estimated ? 0.32 : 0.48)),
                   style: StrokeStyle(lineWidth: width, lineCap: lineCap))
    context.stroke(path, with: .color(color),
                   style: StrokeStyle(lineWidth: min(1.7, width), lineCap: .round,
                                      dash: [2, 14], dashPhase: phase))
  }

  private func node(
    _ title: String, _ value: String?, _ icon: String, _ color: Color, _ width: CGFloat,
    minimumHeight: CGFloat? = nil
  ) -> some View {
    VStack(spacing: 4) {
      Label(title, systemImage: icon)
        .font(density.font(compact ? .caption : .caption2)).foregroundStyle(color).lineLimit(1)
      if let value {
        Text(value).font(density.font(size: compact ? 17 : 20, weight: .semibold, design: .rounded))
          .monospacedDigit().foregroundStyle(Color(white: 0.97))
      }
    }.frame(width: width).padding(.vertical, 8).frame(minHeight: minimumHeight).background(
      charcoal, in: RoundedRectangle(cornerRadius: 10))
      .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color(white: 0.34), lineWidth: 1) }
  }
}

struct FlowReadout: View {
  @Environment(\.dashboardDensity) private var density
  let energy: Energy
  var compact = false

  var body: some View {
    let input = energy.connected == true && !energy.batteryAssisted ? energy.adapter : nil
    let shares = energy.balanced ? energy.shares : nil
    let note = energy.flowNote
    let source = compact && shares == nil && note == nil ? energy.system?.source : nil
    let hasReadings = input != nil || shares != nil || source != nil
    if !compact || hasReadings || note != nil {
      VStack(alignment: .leading, spacing: 4) {
        if !compact || hasReadings {
          HStack(alignment: .firstTextBaseline) {
            if let input { Text("实时输入 " + input.text) }
            if input != nil { Spacer(minLength: 0) }
            if let shares { Text(shares) }
            if let source { Text(source).help("整机功耗来源") }
          }
          .monospacedDigit()
          .lineLimit(compact ? nil : 1)
          .frame(height: compact ? nil : density.points(17), alignment: .leading)
        }
        if compact {
          if let note { Text(note).fixedSize(horizontal: false, vertical: true) }
        } else {
          Text(note ?? " ")
            .lineLimit(2, reservesSpace: true)
            .accessibilityHidden(note == nil)
        }
      }.font(density.font(compact ? .caption2 : .caption)).foregroundStyle(.secondary)
    }
  }
}

struct PowerFlowCard: View {
  @Environment(\.dashboardDensity) private var density
  let energy: Energy
  let battery: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text("Power Flow").font(density.font(.headline))
        Spacer()
        Text(energy.pack == nil
             ? (energy.connected.map { $0 ? "外部供电" : "电池供电" } ?? "供电来源待确认")
             : energy.state)
          .font(density.font(.caption)).foregroundStyle(mint)
      }
      .lineLimit(1)
      .frame(height: density.points(20))
      FlowDiagram(energy: energy, battery: battery)
      FlowReadout(energy: energy)
    }.insetPanel()
  }
}

struct PowerPage: View {
  @Environment(\.dashboardDensity) private var density
  @ObservedObject var model: AppModel
  @State private var span = 60
  var body: some View {
    let e = model.sample.flowEnergy
    let points = model.history.recent(Double(span))
    let hardwareRows = ["CPU", "GPU", "内存", "显示引擎", "神经网络引擎"].compactMap { name in
      e.rails[name].map { (name, $0.text) }
    }
    let sessionRows = comparisonRows(model.comparison)
    VStack(alignment: .leading, spacing: 15) {
      PowerFlowCard(energy: e, battery: model.sample.batteryPresent)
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
