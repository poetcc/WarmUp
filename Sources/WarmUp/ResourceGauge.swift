import SwiftUI

enum ResourceGaugeScale: Equatable {
    case percentage
    case memory(capacityGB: Double, pressure: Int)
    case power
    var maximum: Double { self == .power ? 180 : 100 }

    var memoryCapacity: Double? {
        guard case let .memory(capacity, _) = self else { return nil }
        return capacity
    }
}

func memoryCapacityTick(_ fraction: Double, capacity: Double) -> String? {
    guard capacity > 0 else { return nil }
    let amount = fraction * capacity
    return String(format: amount.rounded() == amount ? "%.0f" : "%.1f", amount)
}

enum ResourceMetric: String, CaseIterable, Identifiable {
    case cpu = "CPU"
    case gpu = "GPU"
    case memory = "内存"
    case power = "整机功耗"

    var id: Self { self }
    var accent: Color {
        switch self {
        case .cpu: return mint
        case .gpu: return ember
        case .memory: return lilac
        case .power: return Color(red: 1, green: 0.77, blue: 0.39)
        }
    }

    var key: KeyPath<PointSample, Double?> {
        switch self {
        case .cpu: return \.cpu
        case .gpu: return \.gpu
        case .memory: return \.ram
        case .power: return \.watts
        }
    }

    @MainActor func read(from model: AppModel) -> ResourceGaugeReading {
        let sample = model.sample
        switch self {
        case .cpu: return ResourceGaugeReading(value: sample.cpuValid ? sample.cpu * 100 : nil)
        case .gpu:
            return ResourceGaugeReading(value: sample.gpu.map { $0 * 100 },
                                        help: sample.gpuUsageSource ?? "暂无系统 GPU 读数")
        case .memory:
            let capacity = sample.vmValid ? Double(sample.memoryTotal) / 1_073_741_824 : 0
            let pressure = model.memoryPressure
            return ResourceGaugeReading(
                value: sample.vmValid ? sample.memoryFraction * 100 : nil,
                scale: .memory(capacityGB: capacity, pressure: pressure),
                help: "系统内存压力 " + ["正常", "偏高", "严重"][pressure]
            )
        case .power:
            let watts = sample.energy.system
            return ResourceGaugeReading(value: watts?.value, scale: .power, estimated: watts?.estimated ?? false,
                                        help: watts?.source ?? "暂无整机功耗读数")
        }
    }
}

struct ResourceGaugeReading {
    let value: Double?
    var scale: ResourceGaugeScale = .percentage
    var estimated = false
    var help = "查看系统监控"
}

struct ResourceGauge: View {
    static let startupSweepDuration = 0.72
    let metric: ResourceMetric
    let data: ResourceGaugeReading
    let points: [PointSample]
    var memoryShowsGB: Binding<Bool>? = nil
    var tileSize: CGSize? = nil
    var startupNeedle: Double? = nil
    var openDetails: (() -> Void)? = nil
    @Environment(\.dashboardDensity) private var density
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var value: Double? { data.value }
    private var scale: ResourceGaugeScale { data.scale }
    private var accent: Color { metric.accent }

    private let pressureColors = [
        Color(red: 0.36, green: 0.85, blue: 0.54),
        Color(red: 1, green: 0.76, blue: 0.32),
        Color(red: 1, green: 0.37, blue: 0.35),
    ]

    private var fraction: Double { min(1, max(0, (value ?? 0) / scale.maximum)) }
    private let startAngle = 135.0
    private let sweep = 270.0

    private var memoryGB: Bool { memoryShowsGB?.wrappedValue == true }

    private var help: String {
        guard metric == .memory else { return data.help }
        return (memoryGB ? "外圈 GB，内圈百分比" : "外圈百分比，内圈 GB") + " · " + data.help
    }

    private var unit: String {
        if scale == .power { return "W" }
        return memoryGB ? "GB" : "%"
    }

    private var reading: String? {
        guard let value, value.isFinite else { return nil }
        if scale == .power { return compactReading(value) }
        if memoryGB, case let .memory(capacity, _) = scale, capacity > 0 {
            return compactReading(capacity * fraction)
        }
        if memoryGB { return nil }
        return String(Int((fraction * 100).rounded()))
    }

    private func compactReading(_ value: Double) -> String {
        let tenths = (value * 10).rounded() / 10
        return String(format: tenths >= 100 ? "%.0f" : "%.1f", tenths)
    }

    private var indicator: Color {
        guard case let .memory(_, pressure) = scale else { return accent }
        return pressureColors[min(2, max(0, pressure))]
    }

    var body: some View {
        let compact = tileSize.map { $0.height < 145 || $0.width < 130 } ?? false
        let inset = density.points(compact ? 7 : 10)
        let spacing = density.points(compact ? 3 : 7)
        let titleHeight = density.points(compact ? 18 : 20)

        VStack(spacing: spacing) {
            HStack(spacing: compact ? 3 : 6) {
                Circle().fill(indicator).frame(width: 5, height: 5)
                Text(metric.rawValue).font(density.font(.caption).weight(.semibold)).lineLimit(1)
                Spacer(minLength: 2)
                if let memoryShowsGB {
                    memoryUnitSwitch(memoryShowsGB, compact: compact)
                }
            }.frame(height: titleHeight)
            if let openDetails {
                Button(action: openDetails) {
                    VStack(spacing: density.points(8)) {
                        dial(height: density.points(132))
                        trend(height: density.points(24))
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(help)
                .accessibilityLabel(metric.rawValue)
                .accessibilityValue(accessibleReading)
            } else if let tileSize {
                adaptiveInstrument(width: tileSize.width - 2 * inset,
                                   height: tileSize.height - 2 * inset - titleHeight - spacing)
                    .help(help)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(metric.rawValue)
                    .accessibilityValue(accessibleReading)
            }
        }
        .padding(inset)
        .frame(width: tileSize?.width, height: tileSize?.height)
        .background(
            LinearGradient(colors: [accent.opacity(0.10), Color(white: 0.086)], startPoint: .top, endPoint: .bottom),
            in: RoundedRectangle(cornerRadius: 14)
        )
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(accent.opacity(0.22)).allowsHitTesting(false) }
    }

    private var accessibleReading: String {
        reading.map { (data.estimated ? "估算 " : "") + $0 + " " + unit } ?? "不可用"
    }

    @ViewBuilder private func adaptiveInstrument(width: CGFloat, height: CGFloat) -> some View {
        let chartHeight = points.count > 1 && min(width, height) >= 116 ? min(32, max(16, height * 0.13)) : 0
        let dialHeight = height - (chartHeight > 0 ? chartHeight + 6 : 0)

        if min(width, dialHeight) >= 91 {
            VStack(spacing: 6) {
                secondaryFace(diameter: min(width, dialHeight, 380))
                    .frame(maxHeight: .infinity)
                if chartHeight > 0 { trend(height: chartHeight) }
            }.frame(height: height)
        } else if width >= 140 && height >= 49 {
            let diameter = min(height, width * 0.5)
            HStack(spacing: 4) {
                secondaryFace(diameter: diameter, includesReadout: false)
                    .frame(width: diameter)
                compactReadout(width: width - diameter - 4, height: height)
            }
        } else {
            compactReadout(width: width, height: height)
        }
    }

    private var secondaryReading: SecondaryGaugeLCD.Reading {
        SecondaryGaugeLCD.Reading(value: reading, unit: unit, estimated: data.estimated)
    }

    private func secondaryFace(diameter: CGFloat, includesReadout: Bool = true) -> some View {
        SecondaryGaugeFace(scale: scale, fraction: value?.isFinite == true ? fraction : nil,
                           accent: accent, diameter: diameter,
                           memoryShowsGB: memoryGB,
                           reading: includesReadout ? secondaryReading : nil)
    }

    private func compactReadout(width: CGFloat, height: CGFloat) -> some View {
        SecondaryGaugeLCD(reading: secondaryReading, digitHeight: min(42, width * 14 / 67, height * 0.63),
                          accent: accent)
            .frame(width: width, height: height)
    }

    private func trend(height: CGFloat) -> some View {
        Trend(points: points, key: metric.key, color: accent, ceiling: scale == .power ? nil : 1)
            .frame(height: height)
            .background(alignment: .bottom) {
                Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
            }
            .accessibilityHidden(true)
    }

    private func memoryUnitSwitch(_ selection: Binding<Bool>, compact: Bool) -> some View {
        Button {
            selection.wrappedValue.toggle()
        } label: {
            HStack(spacing: 0) {
                unitPill("%", selected: !selection.wrappedValue, width: compact ? 19 : 22)
                unitPill("GB", selected: selection.wrappedValue, width: compact ? 19 : 22)
            }.padding(2).background(Color.black.opacity(0.34), in: Capsule())
        }.buttonStyle(.plain)
            .help("切换内存液晶读数（百分比 / GB）")
            .accessibilityLabel("切换内存读数单位")
            .accessibilityValue(unit)
    }

    private func unitPill(_ label: String, selected: Bool, width: CGFloat) -> some View {
        Text(label).font(density.font(size: 9, weight: .semibold, design: .monospaced))
            .foregroundStyle(selected ? Color(white: 0.13) : Color(white: 0.73))
            .frame(width: density.points(width), height: density.points(14))
            .background(selected ? accent : .clear, in: Capsule())
    }

    private func dial(height: CGFloat, includesReadout: Bool = true) -> some View {
        GeometryReader { geometry in
            let diameter = min(geometry.size.width, geometry.size.height)
            let sweepPosition = reduceMotion ? nil : startupNeedle
            let needlePosition = sweepPosition ?? fraction
            let needleAnimation: Animation = sweepPosition != nil
                ? .timingCurve(0.35, 0, 0.22, 1, duration: Self.startupSweepDuration)
                : .easeInOut(duration: 0.65)
            ZStack {
                face(compact: diameter < 98)
                if value != nil || sweepPosition != nil {
                    needle
                        .rotationEffect(.degrees(startAngle + sweep * needlePosition))
                        .animation(reduceMotion ? nil : needleAnimation, value: needlePosition)
                }
                Circle().fill(.linearGradient(colors: [Color(white: 0.44), Color(white: 0.12)],
                                               startPoint: .top, endPoint: .bottom))
                    .overlay { Circle().strokeBorder(.white.opacity(0.19)) }
                    .frame(width: 10, height: 10)
                if includesReadout { readout.offset(y: 132 * 0.32) }
            }
            .frame(width: 132, height: 132)
            .scaleEffect(diameter / 132)
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }.frame(height: height).accessibilityHidden(true)
    }

    private func face(compact: Bool) -> some View {
        Canvas { context, size in
            let radius = size.width / 2 - 2
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let dial = Path(ellipseIn: CGRect(x: 2, y: 2, width: radius * 2, height: radius * 2))
            context.fill(dial, with: .radialGradient(
                Gradient(colors: [Color(white: 0.15), Color(white: 0.075)]),
                center: center, startRadius: 0, endRadius: radius))
            context.stroke(dial, with: .color(.white.opacity(0.16)), lineWidth: 1)

            func point(_ angle: Double, _ distance: CGFloat) -> CGPoint {
                let radians = angle * .pi / 180
                return CGPoint(x: center.x + cos(radians) * distance, y: center.y + sin(radians) * distance)
            }

            func arc(_ distance: CGFloat, _ start: Double, _ end: Double, _ color: Color, width: CGFloat) {
                var path = Path()
                path.addArc(center: center, radius: distance, startAngle: .degrees(start),
                            endAngle: .degrees(end), clockwise: false)
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
            }

            func mark(_ angle: Double, outer: CGFloat, length: CGFloat, color: Color, width: CGFloat) {
                var path = Path()
                path.move(to: point(angle, outer))
                path.addLine(to: point(angle, outer - length))
                context.stroke(path, with: .color(color), lineWidth: width)
            }

            let maxValue = memoryGB ? 16 : Int(scale.maximum)
            let minorStep = memoryGB ? 1 : scale == .power ? 5 : 2
            let majorStep = memoryGB ? 4 : scale == .power ? 30 : 10
            let labelStep = memoryGB ? 4 : scale == .power ? 30 : 20
            arc(radius - 5, startAngle, startAngle + sweep, accent.opacity(0.55), width: 1)
            if scale == .power {
                arc(radius - 5, 360, 405, ember, width: 2)
            }
            for tick in stride(from: 0, through: maxValue, by: compact ? minorStep * 2 : minorStep) {
                let fraction = Double(tick) / Double(maxValue)
                let angle = startAngle + sweep * fraction
                let major = tick.isMultiple(of: majorStep)
                let color = scale == .power && tick >= 150 ? ember : .white
                mark(angle, outer: radius - 8, length: major ? 8 : 3,
                     color: color.opacity(major ? 0.9 : 0.42), width: major ? 1.4 : 0.75)
                if tick.isMultiple(of: labelStep) && (!compact || tick == 0 || tick == maxValue) {
                    let text = memoryGB ? memoryCapacityTick(fraction, capacity: scale.memoryCapacity ?? 0) : String(tick)
                    if let text {
                        let label = Text(text).font(.system(size: 7.5, design: .monospaced))
                        let isEndpoint = tick == 0 || tick == maxValue
                        context.draw(label.foregroundColor(color.opacity(0.74)),
                                     at: point(angle, radius - (isEndpoint ? 28 : 22)))
                    }
                }
            }
            if case let .memory(capacity, pressure) = scale {
                if capacity > 0 || memoryGB {
                    let inner = radius * 0.52
                    arc(inner, 135, 405, accent.opacity(0.3), width: 0.8)
                    for tick in 0...16 {
                        let angle = 135 + 270 * Double(tick) / 16
                        let major = tick.isMultiple(of: 4)
                        mark(angle, outer: inner, length: major ? 4 : 2,
                             color: accent.opacity(major ? 0.85 : 0.4), width: 0.75)
                        if major && !compact {
                            let fraction = Double(tick) / 16
                            let text = memoryGB ? String(Int(fraction * 100)) : memoryCapacityTick(fraction, capacity: capacity)
                            if let text {
                                let label = Text(text).font(.system(size: 6.5, weight: .medium, design: .monospaced))
                                context.draw(label.foregroundColor(accent), at: point(angle, inner - 9))
                            }
                        }
                    }
                }
                // This status band tracks macOS pressure independently from the two usage scales.
                for (index, color) in pressureColors.enumerated() {
                    let start = 65 + 17 * Double(index)
                    arc(radius - 2, start, start + 14, color.opacity(pressure == index ? 1 : 0.45),
                        width: pressure == index ? 2.8 : 1.7)
                }
            }
        }
    }

    private var needle: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            var path = Path()
            path.move(to: CGPoint(x: center.x - 9, y: center.y - 1.8))
            path.addLine(to: CGPoint(x: size.width - 14, y: center.y))
            path.addLine(to: CGPoint(x: center.x - 9, y: center.y + 1.8))
            path.closeSubpath()
            context.fill(path, with: .color(accent))
        }.accessibilityHidden(true)
    }

    private var readout: some View {
        HStack(alignment: .bottom, spacing: 2) {
            SegmentDigits(text: reading ?? "–", color: accent)
            Text(unit).font(.system(size: 9, weight: .semibold, design: .monospaced))
                .frame(width: 12, alignment: .leading)
        }.foregroundStyle(accent)
            .overlay(alignment: .leading) {
                if data.estimated {
                    Text("≈").font(.system(size: 8, design: .monospaced))
                        .foregroundStyle(accent.opacity(0.76))
                        .offset(x: -8)
                }
            }
    }
}

private struct SegmentDigits: View {
    let text: String
    let color: Color
    // Top, upper right, lower right, bottom, lower left, upper left, middle.
    private let masks = [63, 6, 91, 79, 102, 109, 125, 7, 127, 111]
    private let segments: [(CGPoint, CGPoint)] = [
        (.init(x: 2, y: 1), .init(x: 7, y: 1)),
        (.init(x: 8, y: 2), .init(x: 8, y: 6)),
        (.init(x: 8, y: 8), .init(x: 8, y: 12)),
        (.init(x: 2, y: 13), .init(x: 7, y: 13)),
        (.init(x: 1, y: 8), .init(x: 1, y: 12)),
        (.init(x: 1, y: 2), .init(x: 1, y: 6)),
        (.init(x: 2, y: 7), .init(x: 7, y: 7)),
    ]

    var body: some View {
        Canvas { context, _ in
            let digits = Array(text.filter { $0 != "." })
            let padding = max(0, 3 - digits.count)
            let slots = Array(repeating: Character(" "), count: padding) + digits
            for (slot, character) in slots.prefix(3).enumerated() {
                let offset = Double(slot) * 11
                let mask = character == " " ? 0 : (character.wholeNumberValue.map { masks[$0] } ?? 64)
                for (index, line) in segments.enumerated() {
                    var path = Path()
                    path.move(to: CGPoint(x: line.0.x + offset, y: line.0.y))
                    path.addLine(to: CGPoint(x: line.1.x + offset, y: line.1.y))
                    let lit = mask & (1 << index) != 0
                    context.stroke(path, with: .color(color.opacity(lit ? 1 : 0.14)),
                                   style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                }
            }
            if let dot = text.firstIndex(of: ".") {
                let slot = padding + text[..<dot].count - 1
                context.fill(Path(ellipseIn: CGRect(x: Double(slot) * 11 + 9.4, y: 12, width: 1.5, height: 1.5)),
                             with: .color(color))
            }
        }.frame(width: 33, height: 14)
            .accessibilityHidden(true)
    }
}
