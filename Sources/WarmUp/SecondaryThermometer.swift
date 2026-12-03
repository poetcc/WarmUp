import SwiftUI

struct SecondaryThermometer: View {
    let temperature: Double?
    let diameter: CGFloat

    @Environment(\.displayScale) private var displayScale

    private let maximum = 150
    private let start = 133.0
    private let sweep = 274.0
    private let ink = Color(red: 0.22, green: 0.23, blue: 0.22)

    var body: some View {
        let hairline = 1 / max(1, displayScale)
        let pivot = max(3.5, diameter * 0.044)

        ZStack {
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = size.width / 2 - max(1, hairline)
                let faceRadius = radius - max(2, diameter * 0.032)
                let bezel = ring(center: center, radius: radius)
                let face = ring(center: center, radius: faceRadius)
                let top = CGPoint(x: center.x, y: center.y - radius)
                let bottom = CGPoint(x: center.x, y: center.y + radius)

                context.fill(bezel, with: .linearGradient(
                    Gradient(stops: [
                        .init(color: Color(white: 0.68), location: 0),
                        .init(color: Color(white: 0.33), location: 0.34),
                        .init(color: Color(white: 0.20), location: 0.77),
                        .init(color: Color(white: 0.43), location: 1)
                    ]),
                    startPoint: top, endPoint: bottom
                ))
                context.stroke(bezel, with: .color(.white.opacity(0.25)), lineWidth: hairline)
                context.fill(face, with: .radialGradient(
                    Gradient(stops: [
                        .init(color: Color(red: 0.95, green: 0.94, blue: 0.89), location: 0),
                        .init(color: Color(red: 0.91, green: 0.90, blue: 0.84), location: 0.83),
                        .init(color: Color(red: 0.77, green: 0.76, blue: 0.71), location: 1)
                    ]),
                    center: center, startRadius: 0, endRadius: faceRadius
                ))
                context.stroke(face, with: .color(.black.opacity(0.8)), lineWidth: hairline * 1.5)

                drawGraduations(in: context, center: center, radius: faceRadius - max(2, diameter * 0.026),
                                hairline: hairline)
                let unit = Text("°C").font(.system(size: max(6, diameter * 0.078), weight: .medium))
                context.draw(unit.foregroundColor(ink), at: CGPoint(x: center.x, y: center.y + diameter * 0.31))
            }

            if let temperature, temperature.isFinite {
                let fraction = min(1, max(0, temperature / Double(maximum)))
                SecondaryGaugeNeedle(fraction: fraction, angle: start, sweep: sweep,
                                     accent: ink, hairline: hairline, slender: true)
                    .shadow(color: .black.opacity(0.23), radius: hairline, y: hairline)
                    .frame(width: diameter, height: diameter)
                    .transaction { $0.animation = nil }
            }
            Circle()
                .fill(.linearGradient(colors: [Color(white: 0.58), ink], startPoint: .top, endPoint: .bottom))
                .overlay { Circle().strokeBorder(.black.opacity(0.40), lineWidth: hairline) }
                .frame(width: pivot, height: pivot)
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }

    private func drawGraduations(in context: GraphicsContext, center: CGPoint, radius: CGFloat, hairline: CGFloat) {
        let font = Font.system(size: max(6, diameter * 0.065), weight: .medium).monospacedDigit()
        let labelRadius = radius - max(7, diameter * 0.107)
        for value in stride(from: 0, through: maximum, by: 5) {
            let major = value.isMultiple(of: 25)
            let angle = (start + sweep * Double(value) / Double(maximum)) * .pi / 180
            func point(at distance: CGFloat) -> CGPoint {
                CGPoint(x: center.x + cos(angle) * distance, y: center.y + sin(angle) * distance)
            }
            let length = max(1.5, diameter * (major ? 0.061 : 0.028))
            var tick = Path()
            tick.move(to: point(at: radius))
            tick.addLine(to: point(at: radius - length))
            context.stroke(tick, with: .color(graduationColor(at: value).opacity(major ? 1 : 0.84)),
                           lineWidth: major ? max(1, diameter * 0.007) : max(hairline, diameter * 0.003))
            if major {
                context.draw(Text(String(value)).font(font).foregroundColor(ink), at: point(at: labelRadius))
            }
        }
    }

    private func graduationColor(at value: Int) -> Color {
        switch value {
        case ..<30: return Color(red: 0.15, green: 0.41, blue: 0.71)
        case ..<60: return Color(red: 0.17, green: 0.52, blue: 0.30)
        case ..<90: return Color(red: 0.69, green: 0.52, blue: 0.069)
        case ..<120: return Color(red: 0.79, green: 0.37, blue: 0.13)
        default: return Color(red: 0.72, green: 0.19, blue: 0.20)
        }
    }

    private func ring(center: CGPoint, radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                              width: radius * 2, height: radius * 2))
    }
}
