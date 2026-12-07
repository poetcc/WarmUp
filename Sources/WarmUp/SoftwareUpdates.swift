import AppKit
import Combine
import Sparkle
import SwiftUI

@MainActor
final class SoftwareUpdates: ObservableObject {
    static let shared = SoftwareUpdates()

    @Published private(set) var canCheck = false
    @Published private(set) var automaticChecks = false
    @Published private(set) var automaticDownloads = false

    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    private let controller: SPUStandardUpdaterController?

    var isConfigured: Bool { controller != nil }

    private init() {
        let bundle = Bundle.main
        guard let feed = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed), url.scheme == "https", url.host != nil,
              let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else {
            controller = nil
            return
        }

        let controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil
        )
        self.controller = controller
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        controller.updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automaticChecks)
        controller.updater.publisher(for: \.automaticallyDownloadsUpdates).assign(to: &$automaticDownloads)
    }

    func start() {
        controller?.startUpdater()
    }

    func setAutomaticChecks(_ enabled: Bool) {
        controller?.updater.automaticallyChecksForUpdates = enabled
    }

    func setAutomaticDownloads(_ enabled: Bool) {
        guard automaticChecks else { return }
        controller?.updater.automaticallyDownloadsUpdates = enabled
    }

    func check() {
        guard canCheck else { return }
        NSApp.activate(ignoringOtherApps: true)
        controller?.checkForUpdates(nil)
    }
}

struct CheckForUpdatesButton: View {
    @ObservedObject private var updates = SoftwareUpdates.shared

    var body: some View {
        Button("检查更新…", action: updates.check)
            .disabled(!updates.canCheck)
    }
}

struct SoftwareUpdateSettings: View {
    @ObservedObject private var updates = SoftwareUpdates.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("软件更新").font(.headline)
            Toggle("自动检查更新", isOn: Binding(
                get: { updates.automaticChecks }, set: updates.setAutomaticChecks
            ))
            .disabled(!updates.isConfigured)
            Toggle("自动下载并安装更新", isOn: Binding(
                get: { updates.automaticChecks && updates.automaticDownloads },
                set: updates.setAutomaticDownloads
            ))
            .disabled(!updates.automaticChecks)
            HStack {
                if let version = updates.version {
                    Text("当前版本 \(version)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                CheckForUpdatesButton()
            }
            if !updates.isConfigured {
                Text("此构建尚未配置签名更新源。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
