import AppKit
import SwiftUI

enum Readout: String, CaseIterable, Identifiable {
  case cpu = "CPU"
  case gpu = "GPU"
  case ram = "RAM"
  case power = "W"
  var id: Self { self }
  var tint: Color {
    switch self {
    case .cpu: return mint
    case .gpu: return lilac
    case .ram: return Color.blue.opacity(0.8)
    case .power: return ember
    }
  }
  @MainActor func number(_ m: AppModel) -> Double? {
    switch self {
    case .cpu: return m.sample.cpuValid ? m.sample.cpu : nil
    case .gpu: return m.sample.gpu
    case .ram: return m.sample.vmValid ? m.sample.memoryFraction : nil
    case .power: return m.sample.energy.system?.value
    }
  }
  @MainActor func value(_ m: AppModel) -> String {
    self == .power ? fmt(number(m), "W") : percent(number(m))
  }
}
struct Instrument: View {
  let item: Readout, size: CGFloat
  @ObservedObject var model: AppModel
  var body: some View {
    ZStack {
      Circle().fill(charcoal)
      Circle().strokeBorder(item.tint.opacity(0.13), lineWidth: 3).padding(4)
      if let n = item.number(model), item != .power {
        Circle().trim(from: 0, to: min(1, n)).stroke(
          item.tint, style: StrokeStyle(lineWidth: 3, lineCap: .round)
        ).rotationEffect(.degrees(-90)).padding(5)
      }
      VStack(spacing: 1) {
        Text(item.value(model)).font(.system(size: size * 0.21, weight: .medium, design: .rounded))
          .monospacedDigit()
        Text(item == .power ? "POWER" : item.rawValue).font(
          .system(size: size * 0.12, weight: .semibold)
        ).foregroundStyle(item.tint)
      }
    }.frame(width: size, height: size)
  }
}
struct MenuLabel: View {
  @ObservedObject var model: AppModel
  @AppStorage("menuMode") var mode = "仅图标"
  @AppStorage("menuFields") var fields = "CPU,GPU"
  var body: some View {
    HStack(spacing: 4) {
      Image(systemName: model.active ? "flame.fill" : "flame")
      ForEach(
        Readout.allCases.filter {
          mode == $0.rawValue
            || mode == "自定义" && fields.split(separator: ",").contains(Substring($0.rawValue))
        }
      ) { r in
        Text((r == .power ? "" : r.rawValue + " ") + r.value(model)).monospacedDigit()
      }
    }
  }
}
struct MenuPanel: View {
  @ObservedObject var model: AppModel
  @Environment(\.openWindow) var openWindow
  @AppStorage("menuDefaultPower") var defaultPower = false
  @State private var power = false
  private let text = Color(white: 0.97)
  private let muted = Color(white: 0.74)
  private let surface = Color(red: 0.16, green: 0.17, blue: 0.19)
  var body: some View {
    let sample = model.sample
    let energy = sample.energy
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Button { showDashboard(.warm) } label: {
          Label("WarmUp", systemImage: "flame.fill").foregroundStyle(ember)
        }.buttonStyle(.plain).help("打开 WarmUp 主窗口")
          .accessibilityLabel("打开 WarmUp 主窗口")
        Spacer()
        Text(model.phase.rawValue).font(.caption).foregroundStyle(muted)
      }
      HStack(spacing: 4) {
        tab("系统概览", showsPower: false)
        tab("Power Flow", showsPower: true)
      }.padding(4).background(surface, in: RoundedRectangle(cornerRadius: 9))
      VStack(spacing: 9) {
        if power {
          VStack(alignment: .leading, spacing: 7) {
            FlowDiagram(energy: energy, compact: true, battery: sample.batteryPresent)
            if energy.balanced {
              Text(energy.shares).font(.caption.monospacedDigit()).foregroundStyle(text)
            }
            if let system = energy.system {
              Text("整机来源 · " + system.source)
                .font(.caption2).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
            }
          }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(surface, in: RoundedRectangle(cornerRadius: 12))
        } else {
          HStack {
            ForEach([Readout.cpu, .gpu, .ram]) { r in
              Instrument(item: r, size: 68, model: model).frame(maxWidth: .infinity)
            }
          }
          VStack(spacing: 4) {
            let temperatures = [
              sample.temperature.map { _ in "CPU " + model.temperatureText },
              sample.gpuTemperature.map { _ in "GPU " + model.gpuTemperatureText },
            ].compactMap { $0 }
            if !temperatures.isEmpty { Text(temperatures.joined(separator: "   ·   ")) }
            let fans = model.fanText == "不可用" ? "" : "   ·   风扇 " + model.fanText
            Text("热状态 " + model.thermalText + fans)
          }.font(.caption).foregroundStyle(muted)
        }
        Text(
          (model.sample.battery.map { "电量 \($0)%   ·   " } ?? "")
            + (energy.pack == nil ? (sample.pluggedIn ? "外部供电" : "电池供电") : energy.state)
        ).font(.caption).foregroundStyle(muted)
      }.frame(maxWidth: .infinity).frame(minHeight: 198)
      if model.phase == .holding {
        if !model.manualHold {
          Picker("档位", selection: Binding(get: { model.level }, set: model.selectLevel)) {
            ForEach(HeatLevel.allCases) { Text($0.rawValue).tag($0) }
          }.pickerStyle(.segmented)
        }
        HoldStrengthControl(model: model, compact: true)
      }
      Text(model.notice == "短时计算产热 · 风扇由系统自动管理" ? "暖机期间可能卡顿" : model.notice).font(.caption2)
        .foregroundStyle(muted).lineLimit(2)
      HStack {
        Button(model.active ? "停止 " + model.clockText : "快速暖机") {
          if model.active { model.stop() } else { model.start() }
        }.buttonStyle(.borderedProminent)
        Spacer()
        Button("查看详情") { showDashboard(power ? .power : .overview) }
        Button {
          model.toggleFloating()
        } label: {
          Image(systemName: "rectangle.on.rectangle")
        }.help("悬浮表")
        Button {
          model.stop()
          NSApp.terminate(nil)
        } label: {
          Image(systemName: "power")
        }.help("退出")
      }
    }.padding(15).frame(width: 356).foregroundStyle(text).background(charcoal)
      .background { MenuPanelPosition() }
      .tint(ember).environment(\.colorScheme, .dark)
      .onAppear {
        power = defaultPower
        model.menuVisible = true
      }.onDisappear { model.menuVisible = false }
  }

  private func showDashboard(_ page: StudioPage) {
    model.page = page
    openWindow(id: "dashboard")
    NSApp.activate(ignoringOtherApps: true)
  }

  private func tab(_ title: String, showsPower: Bool) -> some View {
    let selected = power == showsPower
    return Button { power = showsPower } label: {
      Text(title).font(.caption.weight(.semibold)).foregroundStyle(selected ? Color.black : text)
        .padding(.vertical, 6).frame(maxWidth: .infinity)
        .background(selected ? ember : .clear, in: RoundedRectangle(cornerRadius: 6))
    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
  }
}

private struct MenuPanelPosition: NSViewRepresentable {
  func makeNSView(context: Context) -> AnchorView { AnchorView() }
  func updateNSView(_ nsView: AnchorView, context: Context) {}

  final class AnchorView: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      NotificationCenter.default.removeObserver(self)
      guard let window else { return }
      for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification] {
        NotificationCenter.default.addObserver(self, selector: #selector(insetPanel),
                                               name: name, object: window)
      }
      DispatchQueue.main.async { [weak self] in self?.insetPanel() }
    }

    @objc private func insetPanel() {
      guard let window, let bounds = window.screen?.visibleFrame else { return }
      let frame = window.frame
      let top = bounds.maxY - 8
      guard frame.maxY > top, top - frame.height >= bounds.minY else { return }
      window.setFrameOrigin(NSPoint(x: frame.minX, y: top - frame.height))
    }
  }
}
@MainActor final class FloatPrefs: ObservableObject {
  static let shared = FloatPrefs()
  @Published var items: Set<Readout> { didSet { save() } }
  @Published var separate: Bool { didSet { save() } }
  @Published var size: Double { didSet { save() } }
  @Published var alpha: Double { didSet { save() } }
  @Published var top: Bool { didSet { save() } }
  @Published var individual: [String: Double] { didSet { save() } }
  init() {
    let d = UserDefaults.standard
    items = Set(
      (d.stringArray(forKey: "orb.items") ?? ["CPU", "GPU", "RAM"]).compactMap(
        Readout.init(rawValue:)))
    separate = d.bool(forKey: "orb.separate")
    top = d.object(forKey: "orb.top") as? Bool ?? true
    size = d.object(forKey: "orb.size") as? Double ?? 66
    alpha = d.object(forKey: "orb.alpha") as? Double ?? 0.92
    individual = d.dictionary(forKey: "orb.sizes") as? [String: Double] ?? [:]
  }
  private func save() {
    let d = UserDefaults.standard
    d.set(items.map(\.rawValue), forKey: "orb.items")
    d.set(separate, forKey: "orb.separate")
    d.set(top, forKey: "orb.top")
    d.set(size, forKey: "orb.size")
    d.set(alpha, forKey: "orb.alpha")
    d.set(individual, forKey: "orb.sizes")
    if AppModel.shared.floatingVisible { FloatingController.shared.show(model: AppModel.shared) }
  }
}
struct DisplaySettings: View {
  @ObservedObject var model: AppModel
  @ObservedObject var prefs = FloatPrefs.shared
  @Environment(\.dismiss) var dismiss
  @AppStorage("menuMode") var mode = "仅图标"
  @AppStorage("menuFields") var fields = "CPU,GPU"
  @AppStorage("menuDefaultPower") var power = false
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("显示设置").font(.title2.bold())
        Spacer()
        Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
      }
      Picker("菜单栏显示", selection: $mode) {
        ForEach(["仅图标", "CPU", "GPU", "RAM", "W", "自定义"], id: \.self) { Text($0).tag($0) }
      }
      if mode == "自定义" {
        HStack {
          ForEach(Readout.allCases) { r in
            Toggle(
              r.rawValue,
              isOn: Binding(
                get: { fields.split(separator: ",").contains(Substring(r.rawValue)) },
                set: { on in
                  var set = Set(fields.split(separator: ",").map(String.init))
                  if on { set.insert(r.rawValue) } else { set.remove(r.rawValue) }
                  fields = set.sorted().joined(separator: ",")
                }))
          }
        }
      }
      Toggle("菜单栏默认打开 Power Flow", isOn: $power)
      Divider()
      Text("桌面悬浮表").font(.headline)
      HStack {
        ForEach(Readout.allCases) { r in
          Toggle(
            r.rawValue,
            isOn: Binding(
              get: { prefs.items.contains(r) },
              set: { on in if on { prefs.items.insert(r) } else { prefs.items.remove(r) } }))
        }
      }
      Toggle("分开摆放", isOn: $prefs.separate)
      Toggle("保持置顶", isOn: $prefs.top)
      Slider(
        value: Binding(
          get: { prefs.size },
          set: {
            prefs.individual = [:]
            prefs.size = $0
          }), in: 48...100
      ) { Text("统一尺寸") }
      if prefs.separate {
        ForEach(Readout.allCases.filter(prefs.items.contains)) { r in
          Slider(
            value: Binding(
              get: { prefs.individual[r.rawValue] ?? prefs.size },
              set: { prefs.individual[r.rawValue] = $0 }), in: 48...100
          ) { Text(r.rawValue + " 尺寸") }
        }
      }
      Slider(value: $prefs.alpha, in: 0.35...1) { Text("不透明度") }
      Button(model.floatingVisible ? "隐藏全部" : "显示悬浮表") { model.toggleFloating() }
    }.padding(24).frame(width: 440).preferredColorScheme(.dark).tint(ember)
  }
}
// Handle primary drags before the hosting view consumes the event for its context menu.
@MainActor private final class GaugePanel: NSPanel {
  let originKey: String
  private var grabOffset: NSPoint?
  private var moved = false
  private var clickCount = 0

  init(placement: String) {
    originKey = "orb.origin." + placement
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
               backing: .buffered, defer: false)
    // Dragging is handled by sendEvent; exclude this panel from system window tiling.
    isMovable = false
    isMovableByWindowBackground = false
    collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenNone, .fullScreenDisallowsTiling]
  }

  override func sendEvent(_ event: NSEvent) {
    switch event.type {
    case .leftMouseDown where !event.modifierFlags.contains(.control):
      grabOffset = event.locationInWindow
      moved = false
      clickCount = event.clickCount
    case .leftMouseDragged where grabOffset != nil:
      clickCount = 0
      if let offset = grabOffset {
        let pointer = convertPoint(toScreen: event.locationInWindow)
        let desired = NSPoint(x: pointer.x - offset.x, y: pointer.y - offset.y)
        let destination = NSScreen.screens.first { $0.frame.contains(pointer) }
        let origin = constrainedOrigin(desired, on: destination ?? screen, snap: false)
        if origin != frame.origin {
          moved = true
          setFrameOrigin(origin)
        }
      }
    case .leftMouseUp where grabOffset != nil:
      grabOffset = nil
      if moved {
        finishMove()
      } else if clickCount == 2 {
        FloatingController.shared.openDashboard?()
      }
      moved = false
      clickCount = 0
    default:
      super.sendEvent(event)
    }
  }

  private func constrainedOrigin(_ origin: NSPoint, on screen: NSScreen?, snap: Bool) -> NSPoint {
    guard let bounds = (screen ?? NSScreen.main)?.visibleFrame else { return origin }
    func align(_ origin: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
      let upper = max(lower, upper)
      if snap && abs(origin - lower) <= 10 { return lower }
      if snap && abs(origin - upper) <= 10 { return upper }
      return min(upper, max(lower, origin))
    }
    return NSPoint(x: align(origin.x, lower: bounds.minX, upper: bounds.maxX - frame.width),
                   y: align(origin.y, lower: bounds.minY, upper: bounds.maxY - frame.height))
  }

  func restorePosition(_ origin: NSPoint) {
    let proposed = NSRect(origin: origin, size: frame.size)
    let target = NSScreen.screens.max { lhs, rhs in
      let left = lhs.visibleFrame.intersection(proposed)
      let right = rhs.visibleFrame.intersection(proposed)
      return left.width * left.height < right.width * right.height
    }
    let display = target.flatMap { $0.visibleFrame.intersects(proposed) ? $0 : nil }
    setFrameOrigin(constrainedOrigin(origin, on: display, snap: false))
  }

  private func finishMove() {
    let origin = constrainedOrigin(frame.origin, on: screen, snap: true)
    if origin != frame.origin { setFrameOrigin(origin) }
    UserDefaults.standard.set(NSStringFromPoint(frame.origin), forKey: originKey)
  }
}

@MainActor final class FloatingController: NSObject {
  static let shared = FloatingController()
  var openDashboard: (() -> Void)?
  private var panels: [String: GaugePanel] = [:]
  private override init() {
    super.init()
    NotificationCenter.default.addObserver(self, selector: #selector(repositionPanels),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
  }
  @objc private func repositionPanels() {
    for panel in panels.values where panel.isVisible { panel.restorePosition(panel.frame.origin) }
  }
  func show(model: AppModel) {
    let prefs = FloatPrefs.shared
    let items = Readout.allCases.filter(prefs.items.contains)
    let groups = prefs.separate ? items.map { [$0] } : (items.isEmpty ? [] : [items])
    let keys = groups.map { prefs.separate ? $0[0].rawValue : "group" }
    for k in Array(panels.keys) where !keys.contains(k) {
      panels.removeValue(forKey: k)?.orderOut(nil)
    }
    for (i, group) in groups.enumerated() {
      let key = keys[i]
      let existing = panels[key]
      let panel = existing ?? GaugePanel(placement: key)
      panel.isOpaque = false
      panel.backgroundColor = .clear
      panel.hasShadow = false
      panel.hidesOnDeactivate = false
      panel.level = prefs.top ? .floating : .normal
      panel.alphaValue = prefs.alpha
      panel.contentView = NSHostingView(
        rootView: OrbStrip(model: model, group: group, prefs: prefs))
      let sizes = group.map {
        prefs.separate ? prefs.individual[$0.rawValue] ?? prefs.size : prefs.size
      }
      panel.setContentSize(
        NSSize(
          width: sizes.reduce(0, +) + Double(group.count - 1) * 2 + 6,
          height: (sizes.max() ?? 66) + 6))
      if existing == nil, let screen = NSScreen.main {
        let stored = UserDefaults.standard.string(forKey: panel.originKey).map(
          NSPointFromString)
        let fallback = NSPoint(
          x: screen.visibleFrame.maxX - panel.frame.width - 12,
          y: screen.visibleFrame.maxY - panel.frame.height - 12 - CGFloat(i) * 105)
        panel.restorePosition(stored ?? fallback)
      } else {
        panel.restorePosition(panel.frame.origin)
      }
      panels[key] = panel
      panel.orderFrontRegardless()
    }
  }
  func hide() { for p in panels.values { p.orderOut(nil) } }
}
private struct OrbStrip: View {
  @ObservedObject var model: AppModel
  let group: [Readout], prefs: FloatPrefs
  var body: some View {
    HStack(spacing: 2) {
      ForEach(group) { r in
        Instrument(
          item: r, size: prefs.separate ? prefs.individual[r.rawValue] ?? prefs.size : prefs.size,
          model: model)
      }
    }
    .padding(3).preferredColorScheme(.dark).contextMenu {
      if model.active { Button("停止计算") { model.stop() } }
      Button("隐藏全部") { model.toggleFloating() }
    }
  }
}
