import AppKit
import Combine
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
@MainActor final class StatusMenuController: NSObject, NSWindowDelegate {
  private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  private let model: AppModel
  private let openDashboard: (StudioPage) -> Void
  private var panel: StatusMenuPanel?
  private var localClickMonitor: Any?
  private var globalClickMonitor: Any?
  private var updates: AnyCancellable?
  private var symbol: String?

  init(model: AppModel, openDashboard: @escaping (StudioPage) -> Void) {
    self.model = model
    self.openDashboard = openDashboard
    super.init()
    statusItem.button?.target = self
    statusItem.button?.action = #selector(toggleMenu(_:))
    statusItem.button?.imagePosition = .imageLeft
    statusItem.button?.setAccessibilityLabel("WarmUp")
    updateLabel()
    updates = model.objectWillChange.merge(with: NotificationCenter.default
      .publisher(for: UserDefaults.didChangeNotification).map { _ in () })
      .receive(on: DispatchQueue.main)
      .sink { [weak self] in self?.updateLabel() }
  }

  private func updateLabel() {
    guard let button = statusItem.button else { return }
    let nextSymbol = model.active ? "flame.fill" : "flame"
    if symbol != nextSymbol {
      symbol = nextSymbol
      button.image = NSImage(systemSymbolName: nextSymbol, accessibilityDescription: nil)
      button.image?.isTemplate = true
    }
    let mode = UserDefaults.standard.string(forKey: "menuMode") ?? "仅图标"
    let fields = (UserDefaults.standard.string(forKey: "menuFields") ?? "CPU,GPU").split(separator: ",")
    let title = Readout.allCases.filter {
      mode == $0.rawValue || mode == "自定义" && fields.contains(Substring($0.rawValue))
    }.map { ($0 == .power ? "" : $0.rawValue + " ") + $0.value(model) }.joined(separator: "  ")
    if button.title != title {
      button.attributedTitle = NSAttributedString(string: title, attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
      ])
      button.setAccessibilityLabel(title.isEmpty ? "WarmUp" : "WarmUp · " + title)
    }
    button.setAccessibilityLabel(title.isEmpty ? "WarmUp" : "WarmUp · " + title)
  }

  @objc private func toggleMenu(_ sender: NSStatusBarButton) {
    if let panel {
      panel.close()
      return
    }
    guard let statusWindow = sender.window,
          let screen = statusWindow.screen ?? NSScreen.main else { return }
    let anchor = statusWindow.convertToScreen(sender.convert(sender.bounds, to: nil))
    let bounds = screen.visibleFrame.insetBy(dx: 8, dy: 8)
    let top = min(anchor.minY, screen.visibleFrame.maxY) - 12
    let heightLimit = max(1, top - bounds.minY)
    let content = StatusMenuHost(rootView: MenuPanel(model: model, panelHeightLimit: heightLimit) {
      [weak self] page in
      guard let self else { return }
      self.panel?.close()
      self.openDashboard(page)
    })
    content.sizingOptions = [.preferredContentSize]
    let panel = StatusMenuPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
    panel.delegate = self
    panel.title = "WarmUp 状态菜单"
    panel.isReleasedWhenClosed = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.level = .popUpMenu
    panel.isMovable = false
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    panel.contentViewController = content
    let place = { [weak panel] (size: NSSize) in
      guard let panel, size.width > 0, size.height > 0 else { return }
      let width = min(size.width, bounds.width)
      let height = min(size.height, heightLimit)
      let x = min(max(anchor.midX - width / 2, bounds.minX), bounds.maxX - width)
      let frame = NSRect(x: x, y: top - height, width: width, height: height)
      if panel.frame != frame { panel.setFrame(frame, display: true) }
    }
    content.sizeChanged = place
    place(content.view.fittingSize)
    self.panel = panel
    model.menuVisible = true
    ExternalDiskStore.shared.setVisible(true)
    panel.makeKeyAndOrderFront(nil)
    monitorOutsideClicks(anchor: anchor)
  }

  private func monitorOutsideClicks(anchor: NSRect) {
    let buttons: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: buttons) { [weak self] event in
      self?.closeIfOutside(anchor: anchor)
      return event
    }
    globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: buttons) { [weak self] _ in
      self?.closeIfOutside(anchor: anchor)
    }
  }

  private func closeIfOutside(anchor: NSRect) {
    guard let panel else { return }
    let point = NSEvent.mouseLocation
    if !panel.frame.contains(point), !anchor.contains(point) { panel.close() }
  }

  func windowWillClose(_ notification: Notification) {
    if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
    if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
    localClickMonitor = nil
    globalClickMonitor = nil
    panel = nil
    model.menuVisible = false
    ExternalDiskStore.shared.setVisible(false)
  }
}

private final class StatusMenuPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  override func cancelOperation(_ sender: Any?) { close() }
}

private final class StatusMenuHost: NSHostingController<MenuPanel> {
  var sizeChanged: ((NSSize) -> Void)?

  override var preferredContentSize: NSSize {
    didSet {
      guard oldValue != preferredContentSize else { return }
      let size = preferredContentSize
      DispatchQueue.main.async { [weak self] in self?.sizeChanged?(size) }
    }
  }
}

struct MenuPanel: View {
  @ObservedObject var model: AppModel
  @ObservedObject private var storage = ExternalDiskStore.shared
  var panelHeightLimit: CGFloat = 560
  var showDashboard: (StudioPage) -> Void = { _ in }
  private let text = Color(white: 0.97)
  private let muted = Color(white: 0.74)
  private let surface = Color(red: 0.16, green: 0.17, blue: 0.19)

  var body: some View {
    let padding: CGFloat = 15
    let spacing: CGFloat = 12
    let controlsHeight: CGFloat = 28
    let bodyLimit = max(1, panelHeightLimit - 2 * (padding + spacing + controlsHeight))
    VStack(alignment: .leading, spacing: spacing) {
      header.frame(height: controlsHeight)
      ViewThatFits(in: .vertical) {
        sections.fixedSize(horizontal: false, vertical: true)
        ScrollView { sections }.frame(height: bodyLimit)
      }.frame(maxHeight: bodyLimit)
      footer.frame(height: controlsHeight)
    }
    .padding(padding)
    .frame(width: 396)
    .fixedSize(horizontal: false, vertical: true)
    .foregroundStyle(text)
    .background(charcoal, in: RoundedRectangle(cornerRadius: 14))
    .tint(ember)
    .environment(\.colorScheme, .dark)
  }

  private var sections: some View {
    VStack(alignment: .leading, spacing: 12) {
      monitoring
      powerFlow
      if !storage.disks.isEmpty || storage.successNotice != nil || storage.notice != nil {
        externalStorage
      }
      if model.phase == .holding {
        if !model.manualHold {
          Picker("档位", selection: Binding(get: { model.level }, set: model.selectLevel)) {
            ForEach(HeatLevel.allCases) { Text($0.rawValue).tag($0) }
          }.pickerStyle(.segmented)
        }
        HoldStrengthControl(model: model, compact: true)
      }
      if model.active || model.notice != "短时计算产热 · 风扇由系统自动管理" {
        Text(model.notice == "短时计算产热 · 风扇由系统自动管理" ? "暖机期间可能卡顿" : model.notice)
          .font(.caption2).foregroundStyle(muted).lineLimit(2)
      }
    }
  }

  private var header: some View {
    HStack(spacing: 12) {
      Button { showDashboard(.warm) } label: {
        HStack(spacing: 8) {
          Image(systemName: "flame.fill")
            .font(.system(size: 14, weight: .semibold)).foregroundStyle(ember)
            .frame(width: 28, height: 28)
            .background(ember.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
          Text("WarmUp").font(.system(size: 16, weight: .semibold))
        }
      }.buttonStyle(.plain).help("打开 WarmUp 主窗口")
        .accessibilityLabel("打开 WarmUp 主窗口")
      Spacer()
      Text(model.phase.rawValue)
        .font(.caption.weight(.medium))
        .foregroundStyle(model.active ? ember : muted)
    }
  }

  private var monitoring: some View {
    let sample = model.sample
    let thermals = [
      sample.temperature.map { _ in "CPU " + model.temperatureText },
      sample.gpuTemperature.map { _ in "GPU " + model.gpuTemperatureText },
      sample.fanRPM.contains(where: { $0 != nil }) ? "风扇 " + model.fanText : nil
    ].compactMap { $0 }
    return VStack(spacing: 9) {
      HStack(spacing: 8) {
        ForEach([Readout.cpu, .gpu, .ram]) { item in
          Instrument(item: item, size: 65, model: model).frame(maxWidth: .infinity)
        }
      }
      Divider()
      HStack(spacing: 7) {
        Label("热状态 " + model.thermalText, systemImage: "thermometer.medium")
        Spacer(minLength: 0)
        if let battery = sample.battery {
          Label("电量 \(battery)%", systemImage: sample.batteryCharging ? "battery.100percent.bolt" : "battery.75percent")
            .monospacedDigit()
        } else if sample.pluggedIn || sample.energy.connected == true {
          Label("外部供电", systemImage: "powerplug")
        }
      }
      if !thermals.isEmpty {
        Text(thermals.joined(separator: "  ·  "))
          .monospacedDigit().lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .font(.caption)
    .foregroundStyle(muted)
    .padding(11)
    .background(surface, in: RoundedRectangle(cornerRadius: 12))
  }

  private var powerFlow: some View {
    let sample = model.sample
    let energy = sample.flowEnergy
    return VStack(alignment: .leading, spacing: 6) {
      HStack {
        Button { showDashboard(.power) } label: {
          Label("Power Flow", systemImage: "bolt.horizontal")
            .font(.callout.weight(.semibold)).foregroundStyle(ember)
        }.buttonStyle(.plain).help("打开能源详情")
        Spacer()
        if let pack = energy.pack {
          Text(energy.state).font(.caption).foregroundStyle(pack.value < 0 ? lilac : mint)
        }
      }
      FlowDiagram(energy: energy, compact: true, battery: sample.batteryPresent)
      FlowReadout(energy: energy, compact: true).foregroundStyle(muted)
    }
    .padding(11)
    .background(surface, in: RoundedRectangle(cornerRadius: 12))
  }

  private var externalStorage: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label("外接存储", systemImage: "externaldrive")
        .font(.callout.weight(.semibold))
      if storage.disks.count > 2 {
        ScrollView { driveRows }.frame(height: 130)
          .accessibilityLabel("外接物理磁盘")
      } else {
        driveRows
      }
      if let success = storage.successNotice {
        Label(success, systemImage: "checkmark.circle.fill")
          .font(.caption).foregroundStyle(mint).lineLimit(2)
      }
      if let notice = storage.notice {
        Text(notice).font(.caption)
          .foregroundStyle(muted).lineLimit(2)
          .help(storage.failure?.localizedDescription ?? notice)
      }
    }
    .padding(11)
    .background(surface, in: RoundedRectangle(cornerRadius: 12))
  }

  private var driveRows: some View {
    VStack(spacing: 0) {
      ForEach(storage.disks) { disk in
        HStack(spacing: 8) {
          VStack(alignment: .leading, spacing: 3) {
            Text(disk.model).font(.caption.weight(.semibold)).lineLimit(1)
            Text(disk.details).font(.caption2.monospacedDigit()).foregroundStyle(muted).lineLimit(1)
            if !disk.volumes.isEmpty {
              Text(disk.volumes.joined(separator: " · ")).font(.caption2)
                .foregroundStyle(muted).lineLimit(1)
            }
          }
          Spacer()
          if storage.ejecting?.id == disk.id {
            ProgressView().controlSize(.small).accessibilityLabel("正在推出 " + disk.model)
          } else {
            Button { storage.eject(disk) } label: {
              Label("推出", systemImage: "eject")
            }
            .controlSize(.small)
            .disabled(storage.ejecting != nil || storage.confirmingDisk != nil)
            .help("推出整块物理盘 " + disk.identifier)
            .accessibilityLabel("推出 " + disk.model + " " + disk.identifier)
          }
        }.padding(.vertical, 6)
        if disk.id != storage.disks.last?.id { Divider() }
      }
    }
  }

  private var footer: some View {
    HStack(spacing: 8) {
      Button(model.active ? "停止 " + model.clockText : "快速暖机") {
        if model.active { model.stop() } else { model.start() }
      }.buttonStyle(.borderedProminent)
      Spacer()
      Button("查看详情") { showDashboard(.overview) }
      Button { model.toggleFloating() } label: {
        Image(systemName: "rectangle.on.rectangle")
      }.help("悬浮表")
      Button {
        model.stop()
        NSApp.terminate(nil)
      } label: {
        Image(systemName: "power")
      }.help("退出")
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
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("设置").font(.title2.bold())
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
      Divider()
      SoftwareUpdateSettings()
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
