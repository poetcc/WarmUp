import SwiftUI

struct SecondaryBatteryGauge: View {
    static let accent = Color(red: 0.58, green: 0.94, blue: 0.73)
    let level: Double?
    let isCharging: Bool
    let availableSize: CGSize

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let height = min(118, availableSize.height, (availableSize.width - 4) / 2.95)
        let boltSize = max(10, height * 0.24)
        let width = min(availableSize.width - boltSize - 4, height * 2.72)

        HStack(spacing: 4) {
            battery(width: width, height: height)
            Image(systemName: "bolt.fill")
                .font(.system(size: boltSize, weight: .semibold))
                .foregroundStyle(Self.accent)
                .frame(width: boltSize)
                .opacity(isCharging ? 1 : 0)
        }
        .accessibilityHidden(true)
    }

    private func battery(width: CGFloat, height: CGFloat) -> some View {
        let terminal = max(4, height * 0.16)
        let border = 1 / max(1, displayScale)
        let inset = max(3, height * 0.09)
        let bodyWidth = width - terminal
        let text = level.map { String(format: "%.0f%%", $0 * 100) } ?? "—"

        return ZStack(alignment: .leading) {
            Canvas { context, size in
                let housing = CGRect(x: border, y: border, width: bodyWidth - 2 * border,
                                     height: height - 2 * border)
                let contact = CGRect(x: housing.maxX - inset, y: height * 0.32,
                                     width: terminal + inset, height: height * 0.36)
                let well = housing.insetBy(dx: inset, dy: inset)
                let top = CGPoint(x: 0, y: 0)
                let bottom = CGPoint(x: 0, y: size.height)
                let contactPath = Path(roundedRect: contact, cornerRadius: terminal * 0.3)
                context.fill(contactPath, with: .linearGradient(
                    Gradient(colors: [Color(white: 0.34), Color(white: 0.12)]),
                    startPoint: CGPoint(x: 0, y: contact.minY), endPoint: CGPoint(x: 0, y: contact.maxY)
                ))
                context.stroke(contactPath, with: .color(.white.opacity(0.22)), lineWidth: border)

                let shell = Path(roundedRect: housing, cornerRadius: height * 0.19)
                context.fill(shell, with: .linearGradient(
                    Gradient(colors: [Color(white: 0.25).opacity(0.87), Color(white: 0.15).opacity(0.94),
                                      Color(white: 0.10).opacity(0.88)]),
                    startPoint: top, endPoint: bottom
                ))
                context.stroke(shell, with: .linearGradient(
                    Gradient(colors: [.white.opacity(0.36), .white.opacity(0.10)]),
                    startPoint: top, endPoint: bottom
                ), lineWidth: border)

                let interior = Path(roundedRect: well, cornerRadius: height * 0.13)
                context.fill(interior, with: .color(Color(white: 0.091)))
                if let level, level > 0 {
                    var fluid = context
                    fluid.clip(to: interior)
                    let area = CGRect(x: well.minX, y: well.minY, width: well.width * min(1, level), height: well.height)
                    fluid.fill(Path(area), with: .linearGradient(
                        Gradient(colors: [Color(red: 0.61, green: 0.89, blue: 0.73),
                                          Color(red: 0.47, green: 0.80, blue: 0.63),
                                          Color(red: 0.35, green: 0.67, blue: 0.51)]),
                        startPoint: top, endPoint: bottom
                    ))
                    if level < 1 {
                        var edge = Path()
                        edge.move(to: CGPoint(x: area.maxX, y: area.minY))
                        edge.addLine(to: CGPoint(x: area.maxX, y: area.maxY))
                        fluid.stroke(edge, with: .color(Self.accent.opacity(0.55)), lineWidth: border)
                    }
                }
                context.fill(interior, with: .linearGradient(
                    Gradient(stops: [.init(color: .white.opacity(0.15), location: 0),
                                     .init(color: .clear, location: 0.48),
                                     .init(color: .black.opacity(0.14), location: 1)]),
                    startPoint: top, endPoint: bottom
                ))
                context.stroke(interior, with: .color(.black.opacity(0.42)), lineWidth: border)
            }
            Text(text)
                .font(.system(size: height * 0.53, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color(white: 0.97))
                .padding(.horizontal, height * 0.115)
                .padding(.vertical, height * 0.028)
                .background(.black.opacity(0.73), in: RoundedRectangle(cornerRadius: height * 0.12))
                .frame(width: bodyWidth)
        }
        .frame(width: width, height: height)
    }
}
