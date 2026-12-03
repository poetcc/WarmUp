import SwiftUI

struct SecondaryGaugeFace: View {
    let scale: ResourceGaugeScale
    let fraction: Double?
    let accent: Color
    let diameter: CGFloat
    var memoryShowsGB = false
    var reading: SecondaryGaugeLCD.Reading?
    @Environment(\.displayScale) private var displayScale

    private let start = 135.0
    private let sweep = 270.0

    var body: some View {
        let hairline = 1 / max(1, displayScale)
        let hubSize = max(6, diameter * 0.068)

        ZStack {
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = size.width / 2 - hairline - 1
                let rim = max(2, radius * 0.045)
                let housing = circle(center, radius: radius)
                let inset = circle(center, radius: radius - rim)
                let vertical = CGPoint(x: center.x, y: center.y - radius)
                let bottom = CGPoint(x: center.x, y: center.y + radius)

                context.fill(housing, with: .linearGradient(
                    Gradient(stops: [.init(color: Color(white: 0.34), location: 0),
                                     .init(color: Color(white: 0.13), location: 0.35),
                                     .init(color: Color(white: 0.075), location: 0.76),
                                     .init(color: Color(white: 0.22), location: 1)]),
                    startPoint: vertical, endPoint: bottom
                ))
                context.stroke(housing, with: .color(.black.opacity(0.67)), lineWidth: hairline)
                context.fill(inset, with: .radialGradient(
                    Gradient(colors: [Color(white: 0.115), Color(white: 0.063), Color(white: 0.041)]),
                    center: center, startRadius: 0, endRadius: radius - rim
                ))
                context.stroke(inset, with: .linearGradient(
                    Gradient(colors: [.black.opacity(0.75), .white.opacity(0.20)]),
                    startPoint: vertical, endPoint: bottom
                ), lineWidth: hairline)

                let ticks = radius - rim - max(3, diameter * 0.022)
                drawScale(in: context, center: center, radius: ticks, hairline: hairline)
                if case let .memory(capacity, pressure) = scale {
                    drawMemory(in: context, center: center, radius: ticks, capacity: capacity,
                               pressure: pressure, hairline: hairline)
                }
            }

            if let fraction {
                SecondaryGaugeNeedle(fraction: fraction, angle: start, sweep: sweep,
                                     accent: accent, hairline: hairline)
                    .shadow(color: .black.opacity(0.72), radius: diameter * 0.006, y: diameter * 0.005)
                    .frame(width: diameter, height: diameter)
                    .transaction { $0.animation = nil }
            }

            Circle()
                .fill(.linearGradient(colors: [Color(white: 0.52), Color(white: 0.10)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    Circle()
                        .fill(Color(white: 0.19).gradient)
                        .padding(max(hairline, hubSize * 0.15))
                }
                .frame(width: hubSize, height: hubSize)

            if let reading {
                SecondaryGaugeLCD(reading: reading, digitHeight: diameter * 0.102, accent: accent)
                    .offset(y: diameter * 0.323)
            }
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }

    private func drawScale(in context: GraphicsContext, center: CGPoint, radius: CGFloat, hairline: CGFloat) {
        let power = scale == .power
        let maxValue = memoryShowsGB ? 16 : Int(scale.maximum)
        let majorStep = memoryShowsGB ? 4 : power ? 30 : 20
        let minorStep = memoryShowsGB ? 1 : (power || diameter < 156 ? 5 : 2)
        let step = diameter < 94 ? majorStep : minorStep
        let mainLength = max(5, diameter * 0.043)
        let labelSize = min(23, max(8, diameter * 0.054))
        let track = radius + max(1.5, diameter * 0.008)

        strokeArc(in: context, center: center, radius: track, from: start, to: start + sweep,
                  color: accent.opacity(0.52), width: max(hairline, diameter * 0.0027))
        if power {
            strokeArc(in: context, center: center, radius: track, from: 360, to: 405,
                      color: ember.opacity(0.91), width: max(1.2, diameter * 0.005))
        }

        for value in stride(from: 0, through: maxValue, by: step) {
            let fraction = Double(value) / Double(maxValue)
            let angle = start + sweep * fraction
            let major = value.isMultiple(of: majorStep)
            let halfway = value.isMultiple(of: majorStep / 2)
            let length = mainLength * (major ? 1 : halfway ? 0.68 : 0.39)
            let weight = major ? max(1.05, diameter * 0.0057) : max(hairline, diameter * 0.0028)
            let base: Color = power && value >= 150 ? ember : Color(white: 0.90)
            let tone = base.opacity(major ? 0.94 : halfway ? 0.62 : 0.34)
            mark(in: context, center: center, radius: radius, angle: angle, length: length,
                 color: tone, width: weight)

            if major, diameter >= 94 || value == 0 || value == maxValue {
                let labelAngle = value == 0 ? angle + 5 : value == maxValue ? angle - 5 : angle
                let location = point(center, radius: radius - mainLength - labelSize * 0.76, angle: labelAngle)
                let text = memoryShowsGB ? memoryCapacityTick(fraction, capacity: scale.memoryCapacity ?? 0) : String(value)
                if let text {
                    let label = Text(text).font(.system(size: labelSize, weight: .medium, design: .monospaced))
                    context.draw(label.foregroundColor(base.opacity(0.91)), at: location)
                }
            }
        }
    }

    private func drawMemory(in context: GraphicsContext, center: CGPoint, radius: CGFloat,
                            capacity: Double, pressure: Int, hairline: CGFloat) {
        if capacity > 0 || memoryShowsGB {
            let inner = radius * 0.53
            let labelSize = min(16, max(6.5, diameter * 0.043))
            strokeArc(in: context, center: center, radius: inner, from: start, to: start + sweep,
                      color: accent.opacity(0.30), width: hairline)
            for index in 0...16 {
                let major = index.isMultiple(of: 4)
                let angle = start + sweep * Double(index) / 16
                mark(in: context, center: center, radius: inner, angle: angle,
                     length: max(2, diameter * (major ? 0.021 : 0.009)),
                     color: accent.opacity(major ? 0.86 : 0.38), width: max(hairline, diameter * 0.0024))
                if major && diameter >= 102 {
                    let fraction = Double(index) / 16
                    let text = memoryShowsGB ? String(Int(fraction * 100)) : memoryCapacityTick(fraction, capacity: capacity)
                    if let text {
                        let label = Text(text).font(.system(size: labelSize, weight: .medium, design: .monospaced))
                        context.draw(label.foregroundColor(accent.opacity(0.86)),
                                     at: point(center, radius: inner - max(3, diameter * 0.018) - labelSize * 0.68,
                                               angle: angle))
                    }
                }
            }
        }
        let colors = [Color(red: 0.36, green: 0.85, blue: 0.54),
                      Color(red: 1, green: 0.76, blue: 0.32),
                      Color(red: 1, green: 0.37, blue: 0.35)]
        for (index, color) in colors.enumerated() {
            let angle = 65 + 17 * Double(index)
            strokeArc(in: context, center: center, radius: radius + max(1.5, diameter * 0.008),
                      from: angle, to: angle + 14, color: color.opacity(index == pressure ? 1 : 0.33),
                      width: max(1, diameter * (index == pressure ? 0.009 : 0.005)))
        }
    }

    private func circle(_ center: CGPoint, radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
    }

    private func point(_ center: CGPoint, radius: CGFloat, angle: Double) -> CGPoint {
        let radians = angle * .pi / 180
        return CGPoint(x: center.x + radius * cos(radians), y: center.y + radius * sin(radians))
    }

    private func mark(in context: GraphicsContext, center: CGPoint, radius: CGFloat, angle: Double,
                      length: CGFloat, color: Color, width: CGFloat) {
        var path = Path()
        path.move(to: point(center, radius: radius, angle: angle))
        path.addLine(to: point(center, radius: radius - length, angle: angle))
        context.stroke(path, with: .color(color), lineWidth: width)
    }

    private func strokeArc(in context: GraphicsContext, center: CGPoint, radius: CGFloat, from: Double,
                           to: Double, color: Color, width: CGFloat) {
        var path = Path()
        path.addArc(center: center, radius: radius, startAngle: .degrees(from), endAngle: .degrees(to), clockwise: false)
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
    }
}

struct SecondaryGaugeNeedle: View {
    let fraction: Double
    let angle: Double
    let sweep: Double
    let accent: Color
    let hairline: CGFloat
    var slender = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var movement: Movement?

    private struct Movement {
        static let duration = 0.65
        let from: Double
        let to: Double
        let start: Date

        func value(at time: Date) -> Double {
            let t = min(1, max(0, time.timeIntervalSince(start) / Self.duration))
            return from + (to - from) * t * t * (3 - 2 * t)
        }
    }

    var body: some View {
        // Interpolate the reading independently of SwiftUI layout and window resizing.
        TimelineView(.animation(minimumInterval: 1 / 60, paused: movement == nil)) { timeline in
            let position = movement?.value(at: timeline.date) ?? fraction
            Canvas { context, size in
                let needle = path(in: CGRect(origin: .zero, size: size), at: position)
                context.fill(needle, with: .color(accent))
                if !slender { context.stroke(needle, with: .color(.white.opacity(0.23)), lineWidth: hairline) }
            }
        }
        .onChange(of: fraction) { previous, next in
            guard !reduceMotion else {
                movement = nil
                return
            }
            let now = Date()
            movement = Movement(from: movement?.value(at: now) ?? previous, to: next, start: now)
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced { movement = nil }
        }
        .task(id: movement?.start) {
            guard movement != nil else { return }
            try? await Task.sleep(for: .seconds(Movement.duration))
            if !Task.isCancelled { movement = nil }
        }
    }

    private func path(in rect: CGRect, at fraction: Double) -> Path {
        let diameter = min(rect.width, rect.height)
        let radians = (angle + sweep * fraction) * .pi / 180
        let x = cos(radians)
        let y = sin(radians)
        let root = slender ? max(0.6, diameter * 0.006) : max(1.25, diameter * 0.013)
        let tail = diameter * (slender ? 0.051 : 0.086)
        let tip = diameter * (slender ? 0.42 : 0.403)
        func point(_ along: CGFloat, _ sideways: CGFloat) -> CGPoint {
            CGPoint(x: rect.midX + x * along - y * sideways, y: rect.midY + y * along + x * sideways)
        }
        return Path { path in
            path.move(to: point(-tail, -root * 0.65))
            path.addLine(to: point(diameter * 0.035, -root))
            path.addLine(to: point(tip, 0))
            path.addLine(to: point(diameter * 0.035, root))
            path.addLine(to: point(-tail, root * 0.65))
            path.closeSubpath()
        }
    }
}

struct SecondaryGaugeLCD: View {
    struct Reading {
        let value: String?
        let unit: String
        let estimated: Bool
    }

    struct Layout {
        var slots = 3
        var unitWidth: CGFloat = 11
        var reservesEstimate = true

        var width: CGFloat {
            CGFloat(slots) * 11 + unitWidth + 5.5 + (reservesEstimate ? 7.5 : 0)
        }
    }

    let reading: Reading
    let digitHeight: CGFloat
    let accent: Color
    var layout = Layout()

    var body: some View {
        let scale = digitHeight / 14
        HStack(alignment: .bottom, spacing: 1.5 * scale) {
            if layout.reservesEstimate {
                Text("≈").opacity(reading.estimated ? 0.8 : 0)
                    .frame(width: 6 * scale, alignment: .center)
            }
            digits
                .frame(width: CGFloat(layout.slots) * 11 * scale, height: digitHeight)
            Text(reading.unit)
                .lineLimit(1)
                .frame(width: layout.unitWidth * scale, alignment: .leading)
        }
        .font(.system(size: 8.5 * scale, weight: .semibold, design: .monospaced))
        .foregroundStyle(accent)
        .padding(.horizontal, 2 * scale)
        .padding(.vertical, 2.6 * scale)
        .background(
            LinearGradient(colors: [Color(white: 0.047), Color(white: 0.082)], startPoint: .top, endPoint: .bottom),
            in: RoundedRectangle(cornerRadius: 3 * scale)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 3 * scale)
                .strokeBorder(.white.opacity(0.12), lineWidth: max(0.5, 0.5 * scale))
        }
        .accessibilityHidden(true)
    }

    private var digits: some View {
        Canvas { context, size in
            let scale = size.height / 14
            let text = reading.value ?? "–"
            let characters = Array(text.filter { $0 != "." })
            let blank = max(0, layout.slots - characters.count)
            let slots = Array(repeating: Character(" "), count: blank) + characters
            let masks = [63, 6, 91, 79, 102, 109, 125, 7, 127, 111]
            // Top, upper right, lower right, bottom, lower left, upper left, middle.
            let lines: [(CGPoint, CGPoint)] = [
                (.init(x: 2, y: 1.2), .init(x: 7, y: 1.2)),
                (.init(x: 8, y: 2.2), .init(x: 8, y: 6.4)),
                (.init(x: 8, y: 7.6), .init(x: 8, y: 11.8)),
                (.init(x: 2, y: 12.8), .init(x: 7, y: 12.8)),
                (.init(x: 1, y: 7.6), .init(x: 1, y: 11.8)),
                (.init(x: 1, y: 2.2), .init(x: 1, y: 6.4)),
                (.init(x: 2, y: 7), .init(x: 7, y: 7)),
            ]
            for (slot, digit) in slots.prefix(layout.slots).enumerated() {
                let mask = digit == " " ? 0 : (digit.wholeNumberValue.map { masks[$0] } ?? 64)
                for (index, line) in lines.enumerated() {
                    let shape = segment(from: line.0, to: line.1)
                    let positioned = shape.applying(CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                                                     tx: Double(slot) * 11 * scale, ty: 0))
                    let lit = mask & (1 << index) != 0
                    context.fill(positioned, with: .color(accent.opacity(lit ? 1 : 0.13)))
                }
            }
            if let dot = text.firstIndex(of: ".") {
                let slot = blank + text[..<dot].count - 1
                let position = CGPoint(x: (Double(slot) * 11 + 9.5) * scale, y: 11.7 * scale)
                context.fill(Path(ellipseIn: CGRect(origin: position, size: CGSize(width: 1.35 * scale,
                                                                                   height: 1.35 * scale))),
                             with: .color(accent))
            }
        }
    }

    private func segment(from start: CGPoint, to end: CGPoint) -> Path {
        let horizontal = start.y == end.y
        let x: CGFloat = horizontal ? 1 : 0
        let y: CGFloat = horizontal ? 0 : 1
        let tip: CGFloat = 0.77
        let width: CGFloat = 0.77
        return Path { path in
            path.move(to: start)
            path.addLine(to: CGPoint(x: start.x + x * tip - y * width, y: start.y + y * tip + x * width))
            path.addLine(to: CGPoint(x: end.x - x * tip - y * width, y: end.y - y * tip + x * width))
            path.addLine(to: end)
            path.addLine(to: CGPoint(x: end.x - x * tip + y * width, y: end.y - y * tip - x * width))
            path.addLine(to: CGPoint(x: start.x + x * tip + y * width, y: start.y + y * tip - x * width))
            path.closeSubpath()
        }
    }
}
