import SwiftUI
import AppKit

enum StudioPage: String, CaseIterable, Identifiable {
  case overview = "总览"
  case warm = "暖机"
  case monitor = "系统监控"
  case power = "能源"
  case device = "电池与设备"
  var id: Self { self }
  var icon: String {
    switch self {
    case .overview: return "square.grid.2x2"
    case .warm: return "flame"
    case .monitor: return "waveform.path.ecg"
    case .power: return "bolt.horizontal"
    case .device: return "laptopcomputer"
    }
  }
}
func percent(_ v: Double?, withUnit: Bool = true) -> String {
  v.map { String(Int(($0 * 100).rounded())) + (withUnit ? "%" : "") } ?? "—"
}
func fmt(_ v: Double?, _ unit: String, digits: Int = 1) -> String {
  v.map { String(format: "%.*f %@", digits, $0, unit) } ?? "—"
}
func bytes(_ n: Double?) -> String {
  n.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .memory) } ?? "—"
}
let charcoal = Color(red: 0.085, green: 0.088, blue: 0.094)
extension View {
  func insetPanel() -> some View {
    padding(16).background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
  }
}
struct Dashboard: View {
  @ObservedObject var model: AppModel
  @State private var settings = false
  @State private var span = 60
  @State private var density = DashboardDensity(screen: NSScreen.main)

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: density.points(10)) {
        Image(systemName: "flame.fill").font(density.font(size: 22, weight: .semibold))
          .foregroundStyle(ember).frame(width: density.points(42), height: density.points(42))
          .background(ember.opacity(0.13), in: RoundedRectangle(cornerRadius: density.points(12)))
        VStack(alignment: .leading, spacing: 3) {
          Text(model.page == .warm ? "WarmUp" : model.page.rawValue)
            .font(density.font(size: 20, weight: .bold))
          Text(model.page == .warm
               ? "\(model.chip) · \(ProcessInfo.processInfo.activeProcessorCount) 核心"
               : "\(ExtendedMonitor.model) · \(model.chip) · 热状态 \(model.thermalText)")
            .font(density.font(.caption)).foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer()
        if model.active && model.page != .warm {
          Button("停止 " + model.clockText) { model.stop() }.tint(ember)
        }
        Button {
          model.toggleFloating()
        } label: {
          Label(model.floatingVisible ? "隐藏悬浮表" : "悬浮仪表", systemImage: "rectangle.on.rectangle")
            .padding(.horizontal, density.points(11)).padding(.vertical, density.points(7))
            .background(card, in: Capsule())
        }.buttonStyle(.plain)
        Button {
          SecondaryWindowController.shared.show(model: model)
        } label: {
          Label("副屏", systemImage: "display")
            .padding(.horizontal, density.points(11)).padding(.vertical, density.points(7))
            .background(card, in: Capsule())
        }.buttonStyle(.plain).help("打开可缩放的副屏监控窗口")
        Button {
          settings = true
        } label: {
          Label("设置", systemImage: "gearshape")
            .padding(.horizontal, density.points(11)).padding(.vertical, density.points(7))
            .background(card, in: Capsule())
        }.buttonStyle(.plain).help("打开设置")
      }
      .padding(.horizontal, density.points(22))
      .padding(.top, density.points(16))
      .padding(.bottom, density.points(10))
      navigation
        .padding(.horizontal, density.points(22)).padding(.bottom, density.points(13))
      ScrollView {
        VStack(alignment: .leading, spacing: density.points(16)) {
          switch model.page {
          case .warm: WarmPage(model: model)
          case .overview: overview
          case .monitor: monitor
          case .power: PowerPage(model: model)
          case .device: device
          }
        }.frame(maxWidth: 920, alignment: .leading)
          .frame(maxWidth: .infinity).padding(.horizontal, density.points(22)).padding(.bottom, density.points(20))
      }.id(model.page)
    }
      .font(density.font(.body))
      .controlSize(density.scale < 0.93 ? .small : .regular)
      .environment(\.dashboardDensity, density)
      .frame(minWidth: DashboardDensity.minimumSize.width, minHeight: DashboardDensity.minimumSize.height)
      .background(Color(white: 0.055))
      .background(DashboardDisplayReader { density = $0 })
      .preferredColorScheme(.dark).tint(ember)
      .sheet(isPresented: $settings) { DisplaySettings(model: model) }
  }
  private var navigation: some View {
    HStack(spacing: 5) {
      ForEach([StudioPage.warm, .overview, .monitor, .power, .device]) { page in
        let selected = model.page == page
        Button {
          model.page = page
        } label: {
          Label(page.rawValue, systemImage: page.icon)
            .font(density.font(size: 12, weight: selected ? .semibold : .medium))
            .lineLimit(1)
            .padding(.vertical, density.points(8))
            .frame(maxWidth: .infinity)
            .foregroundStyle(selected ? ember : Color.secondary)
            .background(selected ? ember.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
      }
    }.padding(4).background(card, in: RoundedRectangle(cornerRadius: 10))
      .accessibilityElement(children: .contain)
      .accessibilityLabel("主窗口导航")
  }
  private var s: SystemSample { model.sample }
  private var pressure: String { ["正常", "偏高", "严重"][model.memoryPressure] }
  private var overview: some View {
    let energy = s.energy
    let supply = s.pluggedIn ? "外接电源" : "电池供电"
    let battery = s.battery.map { "电量 \($0)%" }
    let thermal = "热状态 " + model.thermalText
    let memory = "内存压力 " + pressure
    return VStack(alignment: .leading, spacing: 12) {
      Text("此刻的 Mac").font(density.font(.headline))
      overviewLink("系统状态", icon: "waveform.path.ecg", tone: mint,
                   summary: thermal + "  ·  " + memory, destination: .monitor)
      overviewLink("能源", icon: "bolt", tone: ember,
                   summary: [supply, energy.system?.text, battery].compactMap { $0 }.joined(separator: "  ·  "),
                   destination: .power)
      let disk = s.diskTotal > 0 ? "存储剩余 " + bytes(Double(s.diskFree)) : nil
      let cycles = energy.cycles.map { "电池循环 \($0) 次" }
      overviewLink("电池与设备", icon: "laptopcomputer", tone: lilac,
                   summary: [model.chip, disk, cycles].compactMap { $0 }.joined(separator: "  ·  "),
                   destination: .device)
      if model.active {
        overviewLink(model.phase.rawValue, icon: "flame.fill", tone: ember,
                     summary: "剩余 " + model.clockText, destination: .warm)
      }
    }
  }

  private func overviewLink(_ title: String, icon: String, tone: Color, summary: String,
                            destination: StudioPage) -> some View {
    Button { model.page = destination } label: {
      HStack(spacing: 12) {
        Image(systemName: icon).foregroundStyle(tone).frame(width: density.points(34), height: density.points(34))
          .background(tone.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
        VStack(alignment: .leading, spacing: 4) {
          Text(title).font(density.font(.headline))
          Text(summary).font(density.font(.callout)).foregroundStyle(.secondary).monospacedDigit()
        }
        Spacer()
        Image(systemName: "chevron.forward").font(density.font(.caption).weight(.semibold)).foregroundStyle(.tertiary)
      }.insetPanel().contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
  private var monitor: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("资源历史").font(density.font(.headline))
        Spacer()
        RangePicker(span: $span)
      }
      ForEach(["CPU", "GPU", "内存"], id: \.self) { name in
        let key: KeyPath<PointSample, Double?> =
          name == "CPU" ? \.cpu : name == "GPU" ? \.gpu : \.ram
        HStack {
          Text(name).frame(width: 42, alignment: .leading)
          Trend(
            points: model.history.recent(Double(span)), key: key,
            color: name == "GPU" ? lilac : mint, ceiling: 1, window: Double(span)
          ).frame(height: density.points(32))
          Text(percent(model.history.recent(4).last?[keyPath: key])).monospacedDigit().frame(
            width: 52)
        }
      }
      Divider()
      if !s.cpuCoreGroups.isEmpty {
        CPUCoreChart(groups: s.cpuCoreGroups)
      }
      InfoRows(rows: monitorRows)
    }
  }
  private var monitorRows: [(String, String)] {
    var rows: [(String, String)] = []
    if let source = s.gpuUsageSource { rows.append(("GPU 占用来源", source)) }
    if let gpuPower = s.energy.rails["GPU"] { rows.append(("GPU 功耗", gpuPower.text)) }
    if s.vmValid {
      rows += [
        ("内存 · 已用 / 总量", bytes(Double(s.memoryUsed)) + " / " + bytes(Double(s.memoryTotal))),
        ("App 内存 · 近似", bytes(Double(s.memoryApp))),
        ("联动内存", bytes(Double(s.memoryWired))),
        ("压缩内存 · 实际占用", bytes(Double(s.memoryCompressed))),
        ("可用 / 文件缓存 · 近似",
         bytes(Double(s.memoryTotal - min(s.memoryTotal, s.memoryUsed))) + " / " + bytes(Double(s.cached))),
      ]
    }
    rows.append(("内存压力", pressure))
    if s.memoryValid { rows.append(("Swap", bytes(Double(s.swapUsed)))) }
    if s.diskTotal > 0 { rows.append(("磁盘 · 剩余 / 总量", storage)) }
    if let disk = s.diskRate { rows.append(("磁盘读取 / 写入", rates(disk))) }
    if let network = s.networkRate { rows.append(("网络下载 / 上传 · " + s.networkType, rates(network))) }
    if s.temperature != nil { rows.append((s.temperatureLabel, model.temperatureText)) }
    if s.gpuTemperature != nil { rows.append(("GPU 温度 · 已读测点最高", model.gpuTemperatureText)) }
    if model.fanText != "不可用" { rows.append(("风扇", model.fanText)) }
    rows.append(("系统热压力", model.thermalText))
    return rows
  }

  private func rates(_ values: [Double]) -> String {
    values.map { bytes($0) + "/s" }.joined(separator: " / ")
  }
  private var storage: String {
    s.diskTotal > 0 ? bytes(Double(s.diskFree)) + " / " + bytes(Double(s.diskTotal)) : "—"
  }
  private var device: some View {
    let e = s.energy
    let batteryRows: [(String, String?)] = [
      ("电池状态", e.pack.map { _ in e.state }),
      ("电池端功率", e.pack?.text),
      ("容量健康度 · 估算", e.health.map { fmt($0, "%") }),
      ("设计容量", e.design.map { "\($0) mAh" }),
      ("满充容量", e.full.map { "\($0) mAh" }),
      ("循环次数", e.cycles.map(String.init)),
      (e.temperatureLabel, e.temperature.map { fmt($0, "°C") }),
    ]
    let availableBattery = batteryRows.compactMap { label, value in value.map { (label, $0) } }
    var deviceRows: [(String, String)] = [
      ("设备型号", ExtendedMonitor.model), ("处理器", model.chip),
      ("macOS", ProcessInfo.processInfo.operatingSystemVersionString),
    ]
    if s.vmValid { deviceRows.append(("物理内存", bytes(Double(s.memoryTotal)))) }
    if s.diskTotal > 0 { deviceRows.append(("启动卷 · 剩余 / 总量", storage)) }
    return VStack(alignment: .leading, spacing: 14) {
      if let battery = s.battery {
        Text("\(battery)%").font(density.font(size: 48, weight: .medium, design: .rounded)).foregroundStyle(mint)
      }
      if s.batteryPresent, !availableBattery.isEmpty { InfoRows(rows: availableBattery) }
      Text("设备信息").font(density.font(.headline))
      InfoRows(rows: deviceRows)
    }
  }
}
struct InfoRows: View {
  @Environment(\.dashboardDensity) private var density
  let rows: [(String, String)]
  var body: some View {
    VStack(spacing: 0) {
      ForEach(rows.indices, id: \.self) { i in
        HStack {
          Text(rows[i].0).foregroundStyle(.secondary)
          Spacer()
          Text(rows[i].1).monospacedDigit().multilineTextAlignment(.trailing)
        }.padding(.vertical, density.points(7))
        if i + 1 < rows.count { Divider() }
      }
    }.font(density.font(.callout)).insetPanel()
  }
}
struct RangePicker: View {
  @Environment(\.dashboardDensity) private var density
  @Binding var span: Int
  var body: some View {
    Picker("历史范围", selection: $span) {
      Text("1 分").tag(60)
      Text("5 分").tag(300)
      Text("15 分").tag(900)
    }.labelsHidden().pickerStyle(.segmented).frame(width: density.points(160))
  }
}
struct Trend: View {
  let points: [PointSample], key: KeyPath<PointSample, Double?>, color: Color
  var ceiling: Double? = nil
  var window = 60.0
  var body: some View {
    Canvas { ctx, size in
      let values = points.compactMap { $0[keyPath: key] }
      guard let first = points.first?.t, let last = points.last?.t, last > first, !values.isEmpty
      else { return }
      let scale = ceiling ?? max(1, values.max() ?? 1)
      var path = Path()
      var previous: Double?
      var filtered = 0.0
      for p in points {
        guard let v = p[keyPath: key] else {
          previous = nil
          continue
        }
        if let prior = previous, p.t-prior < 6 {
          filtered += (1-exp(-(p.t-prior)/1.4)) * (v-filtered)
        } else { filtered=v }
        let point = CGPoint(
          x: (1 - (last - p.t) / window) * size.width,
          y: (1 - min(1, max(0, filtered / scale))) * (size.height - 2) + 1)
        if let prior = previous, p.t - prior < 6 {
          path.addLine(to: point)
        } else {
          path.move(to: point)
        }
        previous = p.t
      }
      ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
    }
  }
}
