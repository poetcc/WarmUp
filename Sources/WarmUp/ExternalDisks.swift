import AppKit
import DiskArbitration
import IOKit
import SwiftUI

struct ExternalDisk: Identifiable, Equatable, Sendable {
    let id: UInt64
    let identifier: String
    let model: String
    let bytes: Int64
    let connection: String?
    let volumes: [String]

    var details: String {
        ([ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file), connection, identifier])
            .compactMap { $0 }.joined(separator: " · ")
    }
}

enum ExternalDiskError: LocalizedError, Equatable {
    case deviceChanged
    case invalidInventory
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .deviceChanged: return "外接存储已断开或发生变化，请重新选择。"
        case .invalidInventory: return "暂时无法确认外接物理磁盘。"
        case .commandFailed(let message): return message.isEmpty ? "macOS 未能完成此操作。" : message
        }
    }

    var isBusy: Bool {
        guard case .commandFailed(let message) = self else { return false }
        let lower = message.lowercased()
        return ["dissented by pid", "resource busy", "is in use", "ebusy",
                "failed to unmount", "could not unmount", "could not be unmounted", "couldn't unmount"].contains {
            lower.contains($0)
        }
    }

    var blockingProcess: String? {
        guard case .commandFailed(let message) = self,
              let match = message.range(of: #"(?i)dissented by PID \d+ \([^\r\n)]+\)"#, options: .regularExpression),
              let nameStart = message[match].firstIndex(of: "(") else { return nil }
        let name = message[message.index(after: nameStart)..<message.index(before: match.upperBound)]
        return URL(fileURLWithPath: String(name)).lastPathComponent
    }
}

struct ExternalDiskCommands: Sendable {
    let run: @Sendable ([String]) throws -> Data
    let registryID: @Sendable (String) -> UInt64?

    static let system = Self(run: { try diskutil($0) }, registryID: { mediaRegistryID($0) })

    func list() throws -> [ExternalDisk] {
        let rows = try externalRows()
        guard !rows.isEmpty else { return [] }
        let startup = try startupDisks()
        return try rows.compactMap { row in
            guard let identifier = row["DeviceIdentifier"] as? String, Self.isWholeDiskName(identifier),
                  !startup.contains(identifier),
                  let id = registryID(identifier) else { return nil }
            let info: [String: Any]
            do {
                info = try dictionary(run(["info", "-plist", "/dev/" + identifier]))
            } catch {
                if registryID(identifier) != id { return nil }
                throw error
            }
            guard Self.isExternalPhysical(info, identifier: identifier), registryID(identifier) == id,
                  let bytes = (info["TotalSize"] as? NSNumber)?.int64Value ?? (row["Size"] as? NSNumber)?.int64Value,
                  bytes > 0 else { return nil }

            let volumes = ([row] + (row["Partitions"] as? [[String: Any]] ?? []))
                .compactMap { $0["VolumeName"] as? String }.filter { !$0.isEmpty }
            return ExternalDisk(id: id, identifier: identifier,
                                model: info["MediaName"] as? String ?? "外接磁盘",
                                bytes: bytes, connection: info["BusProtocol"] as? String, volumes: volumes)
        }
    }

    func eject(_ disk: ExternalDisk, force: Bool) throws {
        let device = "/dev/" + disk.identifier
        try revalidate(disk, device: device)
        if force {
            // unmountDisk also follows APFS volumes backed by this physical disk.
            _ = try run(["unmountDisk", "force", device])
            try revalidate(disk, device: device)
        }
        _ = try run(["eject", device])
    }

    private func revalidate(_ disk: ExternalDisk, device: String) throws {
        guard Self.isWholeDiskName(disk.identifier), registryID(disk.identifier) == disk.id else {
            throw ExternalDiskError.deviceChanged
        }
        guard try externalRows().contains(where: { $0["DeviceIdentifier"] as? String == disk.identifier }),
              try !startupDisks().contains(disk.identifier) else { throw ExternalDiskError.deviceChanged }
        let info = try dictionary(run(["info", "-plist", device]))
        guard Self.isExternalPhysical(info, identifier: disk.identifier),
              registryID(disk.identifier) == disk.id else { throw ExternalDiskError.deviceChanged }
    }

    private static func isExternalPhysical(_ info: [String: Any], identifier: String) -> Bool {
        info["DeviceIdentifier"] as? String == identifier
            && info["WholeDisk"] as? Bool == true
            && info["Internal"] as? Bool == false
            && info["VirtualOrPhysical"] as? String != "Virtual"
    }

    private func externalRows() throws -> [[String: Any]] {
        let plist = try dictionary(run(["list", "-plist", "external", "physical"]))
        guard let rows = plist["AllDisksAndPartitions"] as? [[String: Any]] else {
            throw ExternalDiskError.invalidInventory
        }
        return rows
    }

    private func startupDisks() throws -> Set<String> {
        let root = try dictionary(run(["info", "-plist", "/"]))
        guard let parent = root["ParentWholeDisk"] as? String, Self.isWholeDiskName(parent) else {
            throw ExternalDiskError.invalidInventory
        }
        let physicalStores = root["APFSPhysicalStores"] as? [[String: Any]] ?? []
        let stores = physicalStores
            .compactMap { $0["APFSPhysicalStore"] as? String }
            .compactMap { store in
                store.range(of: #"\Adisk[0-9]+"#, options: .regularExpression).map { String(store[$0]) }
            }
        guard root["APFSContainerReference"] == nil || (!stores.isEmpty && stores.count == physicalStores.count) else {
            throw ExternalDiskError.invalidInventory
        }
        return Set(stores + [parent])
    }

    private static func isWholeDiskName(_ name: String) -> Bool {
        name.range(of: #"\Adisk[0-9]+\z"#, options: .regularExpression) != nil
    }

    private func dictionary(_ data: Data) throws -> [String: Any] {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dictionary = plist as? [String: Any] else { throw ExternalDiskError.invalidInventory }
        return dictionary
    }

    private static func diskutil(_ arguments: [String]) throws -> Data {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        task.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        task.environment = environment
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            throw ExternalDiskError.commandFailed(String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return data
    }

    private static func mediaRegistryID(_ identifier: String) -> UInt64? {
        guard let match = IOBSDNameMatching(kIOMainPortDefault, 0, identifier) else { return nil }
        let media = IOServiceGetMatchingService(kIOMainPortDefault, match)
        guard media != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(media) }
        var id: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(media, &id) == KERN_SUCCESS ? id : nil
    }
}

@MainActor
final class ExternalDiskStore: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = ExternalDiskStore()

    @Published private(set) var disks: [ExternalDisk] = []
    @Published private(set) var ejecting: ExternalDisk?
    @Published private(set) var successNotice: String?
    @Published private(set) var notice: String?
    @Published private(set) var failure: ExternalDiskError?
    @Published private(set) var confirmingDisk: ExternalDisk?

    private let commands: ExternalDiskCommands
    private var ejectedMediaIDs: Set<UInt64> = []
    private var successExpiry: Task<Void, Never>?
    private var session: DASession?
    private var scan: Task<Void, Never>?
    private var visible = false
    private var dialog: NSPanel?

    init(commands: ExternalDiskCommands = .system) {
        self.commands = commands
        super.init()
    }

    func setVisible(_ visible: Bool) {
        self.visible = visible
        if visible {
            if ejecting == nil, confirmingDisk == nil {
                notice = nil
                failure = nil
            }
            observeDisks()
            refresh()
        } else {
            scan?.cancel()
        }
    }

    func eject(_ disk: ExternalDisk, force: Bool = false) {
        guard ejecting == nil, confirmingDisk == nil || confirmingDisk?.id == disk.id,
              !force || (confirmingDisk?.id == disk.id && failure?.isBusy == true) else { return }
        ejecting = disk
        failure = nil
        notice = nil
        successExpiry?.cancel()
        successNotice = nil
        scan?.cancel()
        let commands = self.commands
        Task {
            let result = await Task.detached(priority: .utility) {
                Result { try commands.eject(disk, force: force) }
            }.value
            ejecting = nil
            switch result {
            case .success:
                showSuccess(for: disk)
            case .failure(let error):
                let issue = error as? ExternalDiskError ?? .commandFailed(error.localizedDescription)
                failure = issue
                notice = issue.isBusy ? "\(disk.model) 正在使用。" : "未能推出 \(disk.model)。"
                if issue.isBusy && !force, dialog == nil { showBusyDialog(for: disk) }
            }
            refresh()
        }
    }

    private func showSuccess(for disk: ExternalDisk) {
        ejectedMediaIDs.insert(disk.id)
        successNotice = "已推出 \(disk.model)。"
        disks.removeAll { $0.id == disk.id }
        successExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2.5)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.successNotice = nil
            self.successExpiry = nil
            if self.confirmingDisk?.id == disk.id { self.dialog?.close() }
        }
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSPanel === dialog {
            dialog = nil
            confirmingDisk = nil
        }
    }

    private func observeDisks() {
        guard session == nil, let session = DASessionCreate(kCFAllocatorDefault) else { return }
        self.session = session
        let context = Unmanaged.passUnretained(self).toOpaque()
        DARegisterDiskAppearedCallback(session, nil, { _, context in
            MainActor.assumeIsolated { ExternalDiskStore.diskChanged(context) }
        }, context)
        DARegisterDiskDisappearedCallback(session, nil, { _, context in
            MainActor.assumeIsolated { ExternalDiskStore.diskChanged(context) }
        }, context)
        let watchedKeys = [kDADiskDescriptionVolumePathKey, kDADiskDescriptionVolumeNameKey] as CFArray
        DARegisterDiskDescriptionChangedCallback(session, nil, watchedKeys, { _, _, context in
            MainActor.assumeIsolated { ExternalDiskStore.diskChanged(context) }
        }, context)
        DASessionSetDispatchQueue(session, .main)
    }

    private static func diskChanged(_ context: UnsafeMutableRawPointer?) {
        guard let context else { return }
        Unmanaged<ExternalDiskStore>.fromOpaque(context).takeUnretainedValue().refresh()
    }

    private func refresh() {
        guard visible, ejecting == nil else { return }
        scan?.cancel()
        let commands = self.commands
        scan = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(200))
                let available = try await Task.detached(priority: .utility) { try commands.list() }.value
                guard !Task.isCancelled else { return }
                self?.updateInventory(available)
            } catch {
                guard !Task.isCancelled else { return }
                self?.disks = []
                self?.notice = "暂时无法读取外接物理磁盘。"
            }
        }
    }

    func updateInventory(_ available: [ExternalDisk]) {
        // A refresh can still report the same media for a short time after eject succeeds.
        ejectedMediaIDs.formIntersection(available.map(\.id))
        disks = available.filter { !ejectedMediaIDs.contains($0.id) }
    }

    private func showBusyDialog(for disk: ExternalDisk) {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 430, height: 250),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        dialog = panel
        confirmingDisk = disk
        panel.title = "推出外接存储"
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.level = .floating
        panel.contentView = NSHostingView(rootView: ExternalDiskDialog(store: self, disk: disk) { [weak panel] in
            panel?.close()
        })
        panel.center()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }
}

private struct ExternalDiskDialog: View {
    @ObservedObject var store: ExternalDiskStore
    let disk: ExternalDisk
    let close: () -> Void
    @State private var confirmingForce = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(disk.model, systemImage: "externaldrive").font(.title3.bold()).lineLimit(2)
            Text(disk.details).font(.callout).foregroundStyle(.secondary)
            if store.ejecting?.id == disk.id {
                ProgressView("正在推出…").controlSize(.small)
            } else if let issue = store.failure {
                if confirmingForce {
                    Text("强制推出可能中断正在进行的读写，导致未保存的数据丢失。")
                } else if issue.isBusy {
                    Text(issue.blockingProcess.map { "「\($0)」正在使用这个磁盘。保存工作并关闭占用后，可以重试。" }
                         ?? "这个磁盘仍在使用。保存文件并关闭占用它的应用后，可以重试。")
                } else {
                    Text(issue.localizedDescription).lineLimit(4)
                }
            } else {
                Text(store.successNotice ?? store.notice ?? "推出操作已结束。")
            }
            Spacer(minLength: 8)
            HStack {
                if store.ejecting == nil, store.failure?.isBusy == true {
                    Button("取消", role: .cancel) {
                        if confirmingForce { confirmingForce = false } else { close() }
                    }.keyboardShortcut(.cancelAction)
                    Spacer()
                    if confirmingForce {
                        Button("仍要强制推出", role: .destructive) {
                            confirmingForce = false
                            store.eject(disk, force: true)
                        }
                    } else {
                        Button("强制推出…") { confirmingForce = true }
                        Button("重试") { store.eject(disk) }.keyboardShortcut(.defaultAction)
                    }
                } else {
                    Spacer()
                    Button("完成", action: close).keyboardShortcut(.defaultAction)
                        .disabled(store.ejecting?.id == disk.id)
                }
            }
        }.padding(22).frame(width: 430, height: 250)
    }
}
