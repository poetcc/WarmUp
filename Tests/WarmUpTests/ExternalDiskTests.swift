import Foundation
import Combine
import XCTest
@testable import WarmUp

final class ExternalDiskTests: XCTestCase {
    func testOnlyListsWholeExternalMediaAndOmitsExternalStartupDisk() throws {
        let fixture = DiskFixture()
        fixture.listed = ["disk12", "disk13", "disk14", "disk15", "disk12s1"]
        fixture.rootStores = ["disk13s2"]
        fixture.properties["disk14"] = ["Internal": true]
        fixture.properties["disk15"] = ["VirtualOrPhysical": "Virtual"]
        let devices = try fixture.commands.list()
        XCTAssertEqual(devices.map(\.identifier), ["disk12"])
        XCTAssertEqual(devices.first?.id, 72)
        XCTAssertEqual(devices.first?.volumes, ["Work"])
        XCTAssertTrue(fixture.operations.isEmpty)
    }

    func testNormalEjectUsesOnlyWholeDiskWithoutForce() throws {
        let fixture = DiskFixture()
        let disk = try XCTUnwrap(fixture.commands.list().first)
        try fixture.commands.eject(disk, force: false)
        XCTAssertEqual(fixture.operations, [["eject", "/dev/disk12"]])
    }

    @MainActor
    func testSuccessfulEjectRemovesRowAndExpiresSuccessNotice() async throws {
        let fixture = DiskFixture()
        fixture.listed = ["disk12", "disk13"]
        let drives = try fixture.commands.list()
        let disk = try XCTUnwrap(drives.first)
        let otherDisk = try XCTUnwrap(drives.last)
        let store = ExternalDiskStore(commands: fixture.commands)
        store.updateInventory(drives)
        let shown = expectation(description: "success notice shown")
        let hidden = expectation(description: "success notice expired")
        var showedSuccess = false
        let updates = store.$successNotice.sink { notice in
            if notice != nil {
                showedSuccess = true
                shown.fulfill()
            } else if showedSuccess {
                hidden.fulfill()
            }
        }
        defer { updates.cancel() }

        store.eject(disk)
        await fulfillment(of: [shown], timeout: 2)
        XCTAssertEqual(store.successNotice, "已推出 \(disk.model)。")
        XCTAssertEqual(store.disks, [otherDisk])
        store.updateInventory(drives)
        XCTAssertEqual(store.disks, [otherDisk], "A stale scan must not bring back the ejected row")
        store.updateInventory([disk])

        await fulfillment(of: [hidden], timeout: 4)
        XCTAssertNil(store.successNotice)
        XCTAssertNil(store.notice)
        XCTAssertTrue(store.disks.isEmpty)

        fixture.mediaID += 1
        let reconnected = try XCTUnwrap(fixture.commands.list().first)
        store.updateInventory([reconnected])
        XCTAssertEqual(store.disks, [reconnected])
    }

    func testRejectsReusedDiskNumberAndUnmountedStartupDisk() throws {
        let fixture = DiskFixture()
        let disk = try XCTUnwrap(fixture.commands.list().first)
        fixture.mediaID = 73
        XCTAssertThrowsError(try fixture.commands.eject(disk, force: false)) {
            XCTAssertEqual($0 as? ExternalDiskError, .deviceChanged)
        }
        fixture.mediaID = 72
        fixture.rootStores = ["disk12s2"]
        XCTAssertThrowsError(try fixture.commands.eject(disk, force: true))
        XCTAssertTrue(fixture.operations.isEmpty)
    }

    func testForceUnmountsThenEjectsAndRevalidatesBetweenSteps() throws {
        let fixture = DiskFixture()
        let disk = try XCTUnwrap(fixture.commands.list().first)
        try fixture.commands.eject(disk, force: true)
        XCTAssertEqual(fixture.operations, [["unmountDisk", "force", "/dev/disk12"], ["eject", "/dev/disk12"]])

        fixture.operations = []
        fixture.reconnectOnUnmount = true
        XCTAssertThrowsError(try fixture.commands.eject(disk, force: true)) {
            XCTAssertEqual($0 as? ExternalDiskError, .deviceChanged)
        }
        XCTAssertEqual(fixture.operations, [["unmountDisk", "force", "/dev/disk12"]])
    }

    func testBusyReturnsReportedProcessAndDoesNotAutomaticallyForce() throws {
        let fixture = DiskFixture()
        let failure = ExternalDiskError.commandFailed("Unmount failed: dissented by PID 42 (/usr/bin/rsync)")
        fixture.ejectError = failure
        let disk = try XCTUnwrap(fixture.commands.list().first)
        XCTAssertThrowsError(try fixture.commands.eject(disk, force: false)) { error in
            let issue = error as? ExternalDiskError
            XCTAssertEqual(issue?.isBusy, true)
            XCTAssertEqual(issue?.blockingProcess, "rsync")
        }
        XCTAssertEqual(fixture.operations, [["eject", "/dev/disk12"]])
        XCTAssertTrue(ExternalDiskError.commandFailed("At least one volume could not be unmounted").isBusy)
    }
}

// Tests change the fixture only before a command runs or after it completes.
private final class DiskFixture: @unchecked Sendable {
    var listed = ["disk12"]
    var rootStores = ["disk0s2"]
    var mediaID: UInt64 = 72
    var properties: [String: [String: Any]] = [:]
    var operations: [[String]] = []
    var reconnectOnUnmount = false
    var ejectError: ExternalDiskError?

    var commands: ExternalDiskCommands {
        ExternalDiskCommands(run: { try self.run($0) }, registryID: {
            $0 == "disk12" ? self.mediaID : UInt64($0.dropFirst(4))
        })
    }

    private func run(_ arguments: [String]) throws -> Data {
        switch arguments {
        case ["list", "-plist", "external", "physical"]:
            return try plist(["AllDisksAndPartitions": listed.map {
                ["DeviceIdentifier": $0, "Partitions": [["VolumeName": "Work"]]]
            }])
        case ["info", "-plist", "/"]:
            return try plist(["ParentWholeDisk": "disk3", "APFSContainerReference": "disk3",
                              "APFSPhysicalStores": rootStores.map { ["APFSPhysicalStore": $0] }])
        default:
            if arguments.starts(with: ["info", "-plist"]), let path = arguments.last {
                let disk = String(path.dropFirst("/dev/".count))
                var info: [String: Any] = ["DeviceIdentifier": disk, "WholeDisk": true, "Internal": false,
                                          "VirtualOrPhysical": "Physical", "TotalSize": 500_000_000_000,
                                          "MediaName": "USB drive", "BusProtocol": "USB"]
                info.merge(properties[disk] ?? [:]) { _, value in value }
                return try plist(info)
            }
            operations.append(arguments)
            if arguments.first == "unmountDisk", reconnectOnUnmount { mediaID += 1 }
            if let ejectError { throw ejectError }
            return Data()
        }
    }

    private func plist(_ values: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
    }
}
