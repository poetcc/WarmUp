import SwiftUI
import AppKit

@MainActor final class SecondaryWindowController {
    static let shared = SecondaryWindowController()
    private var window: NSWindow?

    func show(model: AppModel) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 450),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "WarmUp · 副屏"
        window.appearance = NSAppearance(named: .darkAqua)
        window.collectionBehavior = [.primary, .fullScreenPrimary]
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: SecondaryDisplay(model: model))
        host.sizingOptions = [.minSize]
        window.contentView = host
        window.contentMinSize = SecondaryDisplay.minimumSize
        window.center()
        window.setFrameAutosaveName("WarmUpSecondaryDisplay")
        self.window = window
        window.makeKeyAndOrderFront(nil)
    }
}

struct SecondaryDisplay: View {
    static let minimumSize = CGSize(width: 232, height: 136)
    @ObservedObject var model: AppModel
    @AppStorage("secondaryDisplay.style") private var style: SecondaryStyle = .gauges
    @AppStorage("secondaryDisplay.metrics") private var selection = SecondaryMetric.defaultSelection
    @AppStorage("secondaryDisplay.trends") private var showTrends = true
    @AppStorage("warm.memoryGaugeShowsGB") private var memoryShowsGB = false
    @AppStorage("secondaryDisplay.order") private var savedOrder = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = 0
    @State private var settings = false
    @State private var drag: TileDrag?
    @State private var draftOrder: [SecondaryMetric]?

    private var orderedMetrics: [SecondaryMetric] {
        var seen = Set<SecondaryMetric>()
        let saved = savedOrder.split(separator: ",").compactMap { Int($0).flatMap(SecondaryMetric.init(rawValue:)) }
        return (saved + SecondaryMetric.allCases).filter { seen.insert($0).inserted }
    }

    private var metrics: [SecondaryMetric] {
        (draftOrder ?? orderedMetrics).filter { selection & $0.flag != 0 }
    }

    private var moveAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.83)
    }

    private struct TileDrag {
        let metric: SecondaryMetric
        let origin: CGRect
        var translation: CGSize = .zero

        var center: CGPoint {
            CGPoint(x: origin.midX + translation.width, y: origin.midY + translation.height)
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let layout = SecondaryLayout(size: geometry.size)
            let visibleMetrics = metrics
            let pageCount = max(1, (visibleMetrics.count + layout.capacity - 1) / layout.capacity)
            let current = min(page, pageCount - 1)
            let displayed = Array(visibleMetrics.dropFirst(current * layout.capacity).prefix(layout.capacity))

            VStack(spacing: layout.gap) {
                header(width: layout.width, current: current, pageCount: pageCount)
                    .frame(height: SecondaryLayout.headerHeight)

                if displayed.isEmpty {
                    Button("选择显示项目") { settings = true }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    tiles(displayed, layout: layout, firstIndex: current * layout.capacity)
                }
            }
            .padding(layout.edge)
            .onChange(of: pageCount) { _, count in page = min(page, count - 1) }
            .onChange(of: geometry.size) { _, _ in finishDrag() }
        }
        .frame(minWidth: Self.minimumSize.width, minHeight: Self.minimumSize.height)
        .background(charcoal.gradient)
        .preferredColorScheme(.dark)
        .tint(ember)
        .onChange(of: selection) { _, _ in
            finishDrag()
            page = 0
        }
        .onChange(of: page) { _, _ in finishDrag() }
    }

    private func tiles(_ displayed: [SecondaryMetric], layout: SecondaryLayout, firstIndex: Int) -> some View {
        let frames = layout.frames(for: displayed.count)
        let slots = Dictionary(uniqueKeysWithValues: zip(displayed, frames))
        let points = showTrends && frames[0].height >= SecondaryTile.trendThreshold ? model.history.recent(60) : []

        return ZStack(alignment: .topLeading) {
            ForEach(displayed) { metric in
                if let frame = slots[metric] {
                    let moving = drag?.metric == metric ? drag : nil
                    tile(metric, size: moving?.origin.size ?? frame.size, points: points)
                        .contentShape(RoundedRectangle(cornerRadius: 14))
                        .shadow(color: .black.opacity(moving == nil ? 0 : 0.5), radius: 10, y: 5)
                        .position(moving?.center ?? CGPoint(x: frame.midX, y: frame.midY))
                        .zIndex(moving == nil ? 0 : 1)
                        .contextMenu {
                            Button("前移一位") { shift(metric, by: -1) }.disabled(metrics.first == metric)
                            Button("后移一位") { shift(metric, by: 1) }.disabled(metrics.last == metric)
                        }
                        .accessibilityAction(named: Text("前移一位")) { shift(metric, by: -1) }
                        .accessibilityAction(named: Text("后移一位")) { shift(metric, by: 1) }
                }
            }
        }
        .frame(width: layout.width, height: layout.height)
        .background {
            SecondaryDragTracking(
                move: { start, location in
                    trackDrag(from: start, to: location, displayed: displayed, frames: frames, firstIndex: firstIndex)
                },
                end: finishDrag
            )
        }
    }

    @ViewBuilder private func tile(_ metric: SecondaryMetric, size: CGSize, points: [PointSample]) -> some View {
        if style == .gauges, let resource = metric.resource {
            ResourceGauge(metric: resource, data: resource.read(from: model), points: points,
                          memoryShowsGB: resource == .memory ? $memoryShowsGB : nil, tileSize: size)
        } else {
            SecondaryTile(metric: metric, reading: metric.read(from: model), points: points, size: size,
                          style: style)
        }
    }

    private func trackDrag(from start: CGPoint, to location: CGPoint, displayed: [SecondaryMetric],
                           frames: [CGRect], firstIndex: Int) -> Bool {
        if drag == nil {
            guard let index = frames.firstIndex(where: { $0.contains(start) }) else { return false }
            let metric = displayed[index]
            let frame = frames[index]
            // Leave the RAM unit switch free to handle clicks and tracking.
            if style == .gauges && metric == .memory && start.y < frame.minY + 32 && start.x > frame.maxX - 62 {
                return false
            }
            drag = TileDrag(metric: metric, origin: frame)
        }
        guard var moving = drag else { return false }
        moving.translation = CGSize(width: location.x - start.x, height: location.y - start.y)
        drag = moving

        if let index = frames.firstIndex(where: { $0.contains(moving.center) }) {
            let order = draftOrder ?? orderedMetrics
            let visible = metrics
            let target = firstIndex + index
            if visible.indices.contains(target),
               let reordered = move(moving.metric, to: visible[target], in: order) {
                withAnimation(moveAnimation) { draftOrder = reordered }
            }
        }
        return true
    }

    private func move(_ metric: SecondaryMetric, to target: SecondaryMetric, in order: [SecondaryMetric])
        -> [SecondaryMetric]? {
        guard let from = order.firstIndex(of: metric), let to = order.firstIndex(of: target), from != to else { return nil }
        var reordered = order
        reordered.remove(at: from)
        reordered.insert(metric, at: to)
        return reordered
    }

    private func finishDrag() {
        guard drag != nil else { return }
        withAnimation(moveAnimation) {
            if let draftOrder { save(draftOrder) }
            draftOrder = nil
            drag = nil
        }
    }

    private func shift(_ metric: SecondaryMetric, by offset: Int) {
        let visible = metrics
        guard let index = visible.firstIndex(of: metric), visible.indices.contains(index + offset),
              let reordered = move(metric, to: visible[index + offset], in: orderedMetrics) else { return }
        withAnimation(moveAnimation) { save(reordered) }
    }

    private func save(_ order: [SecondaryMetric]) {
        savedOrder = order.map { String($0.rawValue) }.joined(separator: ",")
    }

    private func header(width: CGFloat, current: Int, pageCount: Int) -> some View {
        HStack(spacing: 8) {
            Label(
                model.active ? model.phase.rawValue + " " + model.clockText : "实时监控",
                systemImage: model.active ? "flame.fill" : "waveform.path.ecg"
            )
            .font(.system(size: 12, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(model.active ? ember : mint)
            .lineLimit(1)

            if width >= 460 {
                Text(model.chip).foregroundStyle(.secondary).lineLimit(1)
            }

            Spacer(minLength: 2)
            if pageCount > 1 {
                HStack(spacing: 2) {
                    control("上一页", icon: "chevron.left") { page = current - 1 }
                        .disabled(current == 0)
                    Text("\(current + 1)/\(pageCount)")
                        .monospacedDigit()
                        .accessibilityLabel("第 \(current + 1) 页，共 \(pageCount) 页")
                    control("下一页", icon: "chevron.right") { page = current + 1 }
                        .disabled(current >= pageCount - 1)
                }.foregroundStyle(.secondary)
            }
            control("副屏设置", icon: "slider.horizontal.3") { settings.toggle() }
                .popover(isPresented: $settings, arrowEdge: .bottom) { preferences }
        }
        .font(.system(size: 12, weight: .medium))
    }

    private func control(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .frame(width: 26, height: 26)
                .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 3) {
                ForEach(SecondaryStyle.allCases, id: \.self) { option in
                    let selected = style == option
                    Button { style = option } label: {
                        Text(option.rawValue)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(selected ? ember : Color.primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(selected ? ember.opacity(0.16) : .clear,
                                        in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(3)
            .background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("显示风格")

            Toggle("显示历史曲线", isOn: $showTrends)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(orderedMetrics) { metric in
                        Toggle(isOn: Binding(
                            get: { selection & metric.flag != 0 },
                            set: { enabled in
                                if enabled { selection |= metric.flag }
                                else { selection &= ~metric.flag }
                            }
                        )) {
                            Label(metric.title, systemImage: metric.icon)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
            }
            .frame(height: 154)
        }
        .padding(14)
        .frame(width: 220)
        .background(charcoal)
        .environment(\.colorScheme, .dark)
    }
}

private struct SecondaryDragTracking: NSViewRepresentable {
    let move: (CGPoint, CGPoint) -> Bool
    let end: () -> Void

    func makeNSView(context: Context) -> Tracker { Tracker() }

    func updateNSView(_ view: Tracker, context: Context) {
        view.move = move
        view.end = end
    }

    static func dismantleNSView(_ view: Tracker, coordinator: ()) { view.stopTracking() }

    final class Tracker: NSView {
        var move: ((CGPoint, CGPoint) -> Bool)?
        var end: (() -> Void)?
        private var monitor: Any?
        private var start: CGPoint?
        private var isDragging = false

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopTracking()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) {
                [weak self] event in
                guard let self else { return event }
                return self.track(event)
            }
        }

        func stopTracking() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            start = nil
            isDragging = false
        }

        private func track(_ event: NSEvent) -> NSEvent? {
            if event.type == .leftMouseUp {
                let handled = isDragging
                start = nil
                isDragging = false
                if handled { end?() }
                return handled ? nil : event
            }
            guard event.window === window else { return event }
            let point = convert(event.locationInWindow, from: nil)
            if event.type == .leftMouseDown {
                if isDragging { end?() }
                isDragging = false
                start = bounds.contains(point) && !event.modifierFlags.contains(.control) ? point : nil
                return event
            }
            if let start, isDragging || hypot(point.x - start.x, point.y - start.y) >= 5 {
                isDragging = move?(start, point) == true
            }
            return isDragging ? nil : event
        }
    }
}

private enum SecondaryStyle: String, CaseIterable {
    case gauges = "仪表盘"
    case numbers = "大字"
}

struct SecondaryLayout {
    static let headerHeight: CGFloat = 28
    let edge: CGFloat
    let gap: CGFloat
    let width: CGFloat
    let height: CGFloat
    let maxColumns: Int
    let maxRows: Int

    init(size: CGSize) {
        let shortSide = min(size.width, size.height)
        edge = min(18, max(8, shortSide * 0.04))
        gap = min(12, max(7, shortSide * 0.029))
        width = max(1, size.width - 2 * edge)
        height = max(1, size.height - 2 * edge - Self.headerHeight - gap)
        let minimumTileWidth = 104 + min(38, max(0, (size.width - 360) * 0.1))
        maxColumns = max(1, Int((width + gap) / (minimumTileWidth + gap)))
        maxRows = max(1, Int((height + gap) / (112 + gap)))
    }

    var capacity: Int { maxColumns * maxRows }

    func frames(for count: Int) -> [CGRect] {
        let grid = grid(for: count)
        return (0..<count).map { index in
            let row = index / grid.columns
            let column = index % grid.columns
            let items = min(grid.columns, count - row * grid.columns)
            let tileWidth = tileWidth(columns: items)
            return CGRect(x: CGFloat(column) * (tileWidth + gap), y: CGFloat(row) * (grid.tile.height + gap),
                          width: tileWidth, height: grid.tile.height)
        }
    }

    func tileWidth(columns: Int) -> CGFloat {
        (width - CGFloat(columns - 1) * gap) / CGFloat(columns)
    }

    func grid(for count: Int) -> (columns: Int, rows: Int, tile: CGSize) {
        precondition(count > 0 && count <= capacity)
        let candidates = (1...min(count, maxColumns)).compactMap { columns -> (Int, CGSize, CGFloat)? in
            let rows = (count + columns - 1) / columns
            guard rows <= maxRows else { return nil }
            let tile = CGSize(
                width: tileWidth(columns: columns),
                height: (height - CGFloat(rows - 1) * gap) / CGFloat(rows)
            )
            let emptySlots = CGFloat(columns * rows - count)
            let score = abs(log(tile.width / tile.height / 1.45)) + 0.65 * emptySlots
            return (columns, tile, score)
        }
        let best = candidates.min { $0.2 < $1.2 }!
        return (best.0, (count + best.0 - 1) / best.0, best.1)
    }
}

private enum SecondaryMetric: Int, CaseIterable, Identifiable {
    case cpu, gpu, memory, power, battery, cpuTemperature, gpuTemperature, fan, network, disk, thermal

    static let defaultSelection = cpu.flag | gpu.flag | memory.flag | power.flag

    var id: Self { self }
    var flag: Int { 1 << rawValue }

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .memory: return "内存"
        case .power: return "整机功耗"
        case .battery: return "电池"
        case .cpuTemperature: return "CPU 温度"
        case .gpuTemperature: return "GPU 温度"
        case .fan: return "风扇"
        case .network: return "网络"
        case .disk: return "磁盘剩余"
        case .thermal: return "系统热状态"
        }
    }

    var icon: String {
        switch self {
        case .cpu: return "cpu"
        case .gpu: return "square.3.layers.3d"
        case .memory: return "memorychip"
        case .power: return "bolt"
        case .battery: return "battery.75percent"
        case .cpuTemperature, .gpuTemperature, .thermal: return "thermometer.medium"
        case .fan: return "fan"
        case .network: return "network"
        case .disk: return "internaldrive"
        }
    }

    var color: Color {
        switch self {
        case .cpu: return mint
        case .battery: return SecondaryBatteryGauge.accent
        case .gpuTemperature: return lilac
        case .gpu: return ember
        case .memory: return lilac
        case .network, .disk: return Color(red: 0.53, green: 0.72, blue: 0.98)
        case .fan: return .teal
        case .power: return ResourceMetric.power.accent
        case .cpuTemperature, .thermal: return ember
        }
    }

    var historyKey: KeyPath<PointSample, Double?>? {
        switch self {
        case .cpu: return \.cpu
        case .gpu: return \.gpu
        case .memory: return \.ram
        case .power: return \.watts
        default: return nil
        }
    }

    var minimumLCDSlots: Int {
        switch self {
        case .fan: return 5
        case .disk, .network: return 4
        default: return 3
        }
    }

    var resource: ResourceMetric? {
        switch self {
        case .cpu: return .cpu
        case .gpu: return .gpu
        case .memory: return .memory
        case .power: return .power
        default: return nil
        }
    }

    @MainActor private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()

    @MainActor func read(from model: AppModel) -> SecondaryReading {
        let sample = model.sample
        switch self {
        case .cpu:
            return .percent(sample.cpuValid ? sample.cpu : nil)
        case .gpu:
            return .percent(sample.gpu)
        case .memory:
            return .percent(sample.vmValid ? sample.memoryFraction : nil,
                            detail: sample.vmValid ? bytes(Double(sample.memoryUsed)) + " 已用" : nil)
        case .power:
            let watts = sample.energy.system
            let digits = watts.map {
                let rounded = ($0.value * 10).rounded() / 10
                return String(format: rounded < 100 ? "%.1f" : "%.0f", rounded)
            }
            return SecondaryReading(value: digits, unit: "W", estimated: watts?.estimated == true)
        case .battery:
            let status = sample.energy.connected.map { $0 ? "外接电源" : "电池供电" }
            var reading = SecondaryReading.percent(sample.battery.map { Double($0) / 100 },
                                                   detail: sample.batteryCharging ? "正在充电" : status)
            reading.isCharging = sample.batteryCharging
            return reading
        case .cpuTemperature:
            return .temperature(sample.temperature, source: sample.temperatureLabel)
        case .gpuTemperature:
            return .temperature(sample.gpuTemperature, source: nil)
        case .fan:
            let maximum = sample.fanRPM.compactMap { $0 }.max()
            if let maximum {
                return SecondaryReading(value: String(format: "%.0f", maximum), unit: "RPM",
                                        detail: sample.fanRPM.count > 1 ? "最高转速" : nil)
            }
            return SecondaryReading(value: model.fanText == "无风扇" ? "无风扇" : nil)
        case .network:
            guard let rates = sample.networkRate, rates.count == 2 else { return SecondaryReading() }
            let download = Self.byteFormatter.string(fromByteCount: Int64(rates[0]))
                .split(separator: " ", maxSplits: 1)
            return SecondaryReading(value: download.first.map(String.init),
                                    unit: (download.count > 1 ? String(download[1]) : "B") + "/s ↓",
                                    detail: Self.byteFormatter.string(fromByteCount: Int64(rates[1])) + "/s ↑")
        case .disk:
            guard sample.diskTotal > 0 else { return SecondaryReading() }
            let free = Self.byteFormatter.string(fromByteCount: sample.diskFree)
                .split(separator: " ", maxSplits: 1)
            return SecondaryReading(value: free.first.map(String.init), unit: free.count > 1 ? String(free[1]) : "")
        case .thermal:
            return SecondaryReading(value: model.thermalText)
        }
    }
}

private struct SecondaryReading {
    var value: String? = nil
    var unit = ""
    var detail: String? = nil
    var estimated = false
    var measurement: Double? = nil
    var isCharging = false

    var displayValue: String? {
        value.map { estimated ? "≈" + $0 : $0 }
    }

    var segmentValue: String? {
        guard let value else { return nil }
        let decimalSeparator = Locale.current.decimalSeparator ?? "."
        let text = value.replacingOccurrences(of: decimalSeparator, with: ".")
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({ part in
            !part.isEmpty && part.allSatisfy { $0.wholeNumberValue.map { (0...9).contains($0) } ?? false }
        }) else { return nil }
        return text
    }

    static func percent(_ value: Double?, detail: String? = nil) -> Self {
        Self(value: value.map { String(format: "%.0f", $0 * 100) }, unit: "%", detail: detail, measurement: value)
    }

    static func temperature(_ value: Double?, source: String?) -> Self {
        Self(value: value.map { String(format: "%.0f", $0) }, unit: "°C",
             detail: value == nil ? nil : source, measurement: value)
    }
}

private struct SecondaryTile: View {
    static let trendThreshold: CGFloat = 162
    let metric: SecondaryMetric
    let reading: SecondaryReading
    let points: [PointSample]
    let size: CGSize
    let style: SecondaryStyle

    var body: some View {
        let inset = min(18, max(8, size.height * 0.075))
        let spacing: CGFloat = size.height < 120 ? 4 : 8
        let titleHeight: CGFloat = size.height >= 250 ? 22 : 18
        let chartHeight = min(48, max(20, size.height * 0.11))
        let chart = metric.historyKey != nil && points.count > 1
        let contentHeight = size.height - 2 * inset - titleHeight - spacing - (chart ? chartHeight + spacing : 0)

        VStack(alignment: .leading, spacing: spacing) {
            Label(metric.title, systemImage: metric.icon)
                .font(.system(size: titleHeight - 6, weight: .semibold))
                .foregroundStyle(metric.color)
                .lineLimit(1)
                .frame(height: titleHeight)

            instrument(width: size.width - 2 * inset, height: contentHeight)
                .frame(maxWidth: .infinity)
                .frame(height: contentHeight)

            if let key = metric.historyKey, chart {
                Trend(points: points, key: key, color: metric.color.opacity(0.72),
                      ceiling: metric == .power ? nil : 1)
                    .frame(height: chartHeight)
                    .background(alignment: .bottom) {
                        Rectangle().fill(.white.opacity(0.09)).frame(height: 1)
                    }
                    .accessibilityHidden(true)
            }
        }
        .padding(inset)
        .frame(width: size.width, height: size.height)
        .background {
            if style == .gauges {
                RoundedRectangle(cornerRadius: 14).fill(
                    LinearGradient(colors: [metric.color.opacity(0.10), Color(white: 0.086)],
                                   startPoint: .top, endPoint: .bottom)
                )
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(metric.color.opacity(0.22)) }
            } else {
                RoundedRectangle(cornerRadius: 10).fill(Color(white: 0.095))
                    .overlay(alignment: .leading) {
                        Capsule().fill(metric.color.opacity(0.67)).frame(width: 2).padding(.vertical, 9)
                    }
            }
        }
        .help(reading.detail ?? metric.title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(metric.title)
        .accessibilityValue(reading.displayValue.map { [$0, reading.unit, reading.detail ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " ") } ?? "不可用")
    }

    @ViewBuilder private func instrument(width: CGFloat, height: CGFloat) -> some View {
        if style == .gauges && metric == .battery {
            let status = height >= 68 ? reading.detail : nil
            VStack(spacing: 5) {
                SecondaryBatteryGauge(level: reading.measurement,
                                      isCharging: reading.isCharging,
                                      availableSize: CGSize(width: width, height: height - (status == nil ? 0 : 18)))
                if let status { detailLabel(status) }
            }
        } else if style == .gauges && (metric == .cpuTemperature || metric == .gpuTemperature) {
            thermometer(width: width, height: height)
        } else {
            readout(width: width, height: height)
        }
    }

    @ViewBuilder private func thermometer(width: CGFloat, height: CGFloat) -> some View {
        let layout = SecondaryGaugeLCD.Layout(unitWidth: 12, reservesEstimate: false)
        let digitHeight = min(30, height * 0.16, width * 14 / layout.width)
        let gap: CGFloat = 5
        let diameter = min(300, width, height - digitHeight * 1.38 - gap)

        if width >= 130 && height >= 49 && (diameter < 78 || width > height * 1.75) {
            let compactDiameter = min(230, height, width * 0.49)
            HStack(spacing: gap) {
                SecondaryThermometer(temperature: reading.measurement, diameter: compactDiameter)
                readout(width: width - compactDiameter - gap, height: height)
            }
        } else if diameter >= 64 {
            VStack(spacing: gap) {
                SecondaryThermometer(temperature: reading.measurement, diameter: diameter)
                SecondaryGaugeLCD(reading: lcdReading(reading.segmentValue), digitHeight: digitHeight,
                                  accent: metric.color, layout: layout)
            }
        } else {
            readout(width: width, height: height)
        }
    }

    private func lcdReading(_ value: String?) -> SecondaryGaugeLCD.Reading {
        .init(value: value, unit: reading.unit, estimated: reading.estimated)
    }

    private func readout(width: CGFloat, height: CGFloat) -> some View {
        let isTemperature = metric == .cpuTemperature || metric == .gpuTemperature
        let detail = height >= 60 && (!isTemperature || width >= 110) ? reading.detail : nil
        let numberHeight = height - (detail == nil ? 0 : 17)
        let segments = reading.segmentValue
        return VStack(spacing: 3) {
            if segments != nil || reading.value == nil {
                let digitCount = segments?.filter { $0 != "." }.count ?? 0
                let layout = SecondaryGaugeLCD.Layout(
                    slots: max(metric.minimumLCDSlots, digitCount),
                    unitWidth: CGFloat(reading.unit.count) * 5.9,
                    reservesEstimate: metric == .power
                )
                SecondaryGaugeLCD(reading: lcdReading(segments),
                                  digitHeight: min(96, numberHeight * 0.68, width * 14 / layout.width),
                                  accent: metric.color, layout: layout)
            } else {
                textReadout(numberSize: min(96, max(21, numberHeight * 0.68)))
            }
            if let detail { detailLabel(detail) }
        }
        .frame(maxWidth: .infinity)
    }

    private func detailLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .lineLimit(1)
            .foregroundStyle(.secondary)
    }

    private func textReadout(numberSize: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(reading.displayValue ?? "—")
                .font(.system(size: numberSize, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(min(1, 21 / numberSize))
            if reading.value != nil, !reading.unit.isEmpty {
                Text(reading.unit)
                    .font(.system(size: numberSize >= 42 ? 14 : 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }
}
