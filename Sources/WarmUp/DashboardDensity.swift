import AppKit
import CoreGraphics
import SwiftUI

struct DashboardDensity: Equatable {
    static let minimumSize = CGSize(width: 600, height: 485)
    let scale: CGFloat

    init(builtInWidth: CGFloat, millimeters: CGFloat) {
        // Match the physical size of the existing design at the More Space setting.
        let referenceWidth = millimeters > 0 ? millimeters * (1800 / 302.0) : 1800
        scale = min(1, max(0.84, builtInWidth / referenceWidth))
    }

    @MainActor init(screen: NSScreen?) {
        guard let screen,
              let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
              CGDisplayIsBuiltin(id) != 0 else {
            self.init()
            return
        }
        self.init(builtInWidth: screen.frame.width, millimeters: CGDisplayScreenSize(id).width)
    }

    init() { scale = 1 }

    func points(_ value: CGFloat) -> CGFloat { (value * scale).rounded() }

    func font(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size * scale, weight: weight, design: design)
    }

    func font(_ style: Font.TextStyle) -> Font {
        guard scale < 0.999 else { return .system(style) }
        switch style {
        case .title: return font(size: 22)
        case .headline: return font(size: 13, weight: .semibold)
        case .callout: return font(size: 12)
        case .caption: return font(size: 11)
        case .caption2: return font(size: 10)
        default: return font(size: 13)
        }
    }

    @MainActor static var preferredWindowSize: CGSize {
        let screen = NSScreen.main
        let density = DashboardDensity(screen: screen)
        let visibleHeight = screen.map {
            NSWindow.contentRect(forFrameRect: $0.visibleFrame, styleMask: [.titled]).height
        } ?? 915
        return CGSize(width: max(minimumSize.width, density.points(740)),
                      height: max(minimumSize.height, min(visibleHeight, density.points(915))))
    }
}

private struct DashboardDensityKey: EnvironmentKey {
    static let defaultValue = DashboardDensity()
}

extension EnvironmentValues {
    var dashboardDensity: DashboardDensity {
        get { self[DashboardDensityKey.self] }
        set { self[DashboardDensityKey.self] = newValue }
    }
}

struct DashboardDisplayReader: NSViewRepresentable {
    let onChange: (DashboardDensity) -> Void

    func makeNSView(context: Context) -> ScreenView { ScreenView() }

    func updateNSView(_ view: ScreenView, context: Context) {
        view.onChange = onChange
    }

    final class ScreenView: NSView {
        var onChange: ((DashboardDensity) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let window else { return }
            center.addObserver(self, selector: #selector(updateDensity), name: NSWindow.didChangeScreenNotification,
                               object: window)
            center.addObserver(self, selector: #selector(updateDensity),
                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
            updateDensity()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        @objc private func updateDensity() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                self.onChange?(DashboardDensity(screen: window.screen ?? NSScreen.main))
            }
        }
    }
}
