import SwiftUI
import AppKit

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    var openDashboard: (() -> Void)?
    private var statusMenu: StatusMenuController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel.shared
        statusMenu = StatusMenuController(model: model) { [weak self] page in
            model.page = page
            self?.openDashboard?()
        }
        SoftwareUpdates.shared.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard let openDashboard else { return true }
        openDashboard()
        return false
    }
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppModel.shared.stop()
            AppModel.shared.energyUsage.finish()
        }
    }
}

private struct DashboardReopenAction: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    let delegate: AppDelegate

    func body(content: Content) -> some View {
        content.onAppear {
            let action = openWindow
            let reveal = {
                action(id: "dashboard")
                NSApp.activate(ignoringOtherApps: true)
            }
            delegate.openDashboard = reveal
            FloatingController.shared.openDashboard = {
                AppModel.shared.page = .warm
                reveal()
            }
        }
    }
}

struct WarmUpApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel.shared
    var body: some Scene {
        let preferredSize = DashboardDensity.preferredWindowSize
        Window("WarmUp · 暖机仪表台", id: "dashboard") {
            Dashboard(model: model)
                .modifier(DashboardReopenAction(delegate: delegate))
        }
        .defaultSize(width: preferredSize.width, height: preferredSize.height)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) { CheckForUpdatesButton() }
            CommandGroup(replacing: .newItem) {}
            CommandMenu("暖机") {
                Button("停止计算") { model.stop() }.keyboardShortcut(".", modifiers: .command)
                Button("显示 / 隐藏悬浮仪表") { model.toggleFloating() }.keyboardShortcut("f", modifiers: [.command, .shift])
            }
        }
    }
}
@main
enum EntryPoint {
    static func main() {
        if CommandLine.arguments.contains("--worker") { runWorker() }
        else if CommandLine.arguments.contains("--sample") {
            let monitor = SystemMonitor()
            monitor.sample { _ in
                DispatchQueue.main.asyncAfter(deadline: .now()+1.2) {
                    monitor.sample { s in
                        print("Device",ExtendedMonitor.model,SystemMonitor.chipName)
                        print("CPU", percent(s.cpuValid ? s.cpu : nil))
                        for group in s.cpuCoreGroups {
                            print(group.name, group.cores.map {
                                "\($0.systemIdentifier) \(percent($0.load)) \(fmt($0.frequencyMHz, "MHz", digits: 0))"
                            })
                        }
                        print("GPU",percent(s.gpu),"memory",s.memoryUsed,"cache",s.cached,"swap",s.swapUsed,"valid",s.memoryValid)
                        print("GPU source",s.gpuUsageSource ?? "—","driver",percent(s.gpuDriverUsage))
                        print("Memory bytes",s.memoryApp,s.memoryWired,s.memoryCompressed,"total",s.memoryTotal)
                        print("Disk",s.diskRate as Any,"network",s.networkType,s.networkRate as Any)
                        print("Battery",s.battery as Any,"fan",s.fanRPM,"CPU temperature",s.temperature as Any,"GPU temperature",s.gpuTemperature as Any)
                        print("Energy",s.energy)
                        exit(s.memoryValid ? 0 : 1)
                    }
                }
            }
            RunLoop.main.run()
        } else { WarmUpApp.main() }
    }
}
