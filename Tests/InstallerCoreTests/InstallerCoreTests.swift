import XCTest
@testable import InstallerCore

func usb(_ overrides: [String: Any] = [:]) -> [String: Any] {
    var d: [String: Any] = ["DeviceIdentifier": "disk7", "Internal": false, "WholeDisk": true, "Removable": true,
                            "Writable": true, "BusProtocol": "USB", "DeviceBlockSize": 512, "DeviceTreePath": "port1",
                            "VirtualOrPhysical": "Physical", "MediaName": "Test USB", "TotalSize": NSNumber(value: 64 * GiB)]
    for (k, v) in overrides { d[k] = v }
    return d
}

final class SafetyTests: XCTestCase {
    func testEligibleFilter() {
        XCTAssertTrue(Disks.eligible(usb()))
        let bad: [String: Any] = ["Internal": true, "WholeDisk": false, "Removable": false, "Writable": false,
                                  "DeviceBlockSize": 4096, "BusProtocol": "PCI", "VirtualOrPhysical": "Virtual",
                                  "DeviceIdentifier": "disk7s1", "TotalSize": NSNumber(value: UInt64(3) << 40)]
        for (k, v) in bad { XCTAssertFalse(Disks.eligible(usb([k: v])), k) }
    }

    func testSwappedDriveIsRejected() {
        let target = Disks.drive(info: usb(), partitions: [])
        let other = Disks.drive(info: usb(["DeviceTreePath": "port2"]), partitions: [])
        XCTAssertThrowsError(try Disks.guardDrive(target, list: { [other] }))
        XCTAssertNoThrow(try Disks.guardDrive(target, list: { [target] }))
    }

    func testChangedLayoutIsRejected() {
        let target = Disks.drive(info: usb(), partitions: [])
        let changed = Disks.drive(info: usb(), partitions: [["Content": "Apple_HFS", "Size": 1]])
        XCTAssertThrowsError(try Disks.guardDrive(target, layout: true, list: { [changed] }))
        XCTAssertNoThrow(try Disks.guardDrive(target, layout: false, list: { [changed] }))
    }

    func testPlanRejectsDuplicateNames() {
        let d = Disks.drive(info: usb(), partitions: [])
        let sha = String(repeating: "a", count: 64)
        let plan = WritePlan(drive: d, isos: [.init(path: "/a/x.iso", sha256: sha, size: 1), .init(path: "/b/X.ISO", sha256: sha, size: 1)], apps: [])
        XCTAssertThrowsError(try plan.validate())
    }
}

final class LayoutTests: XCTestCase {
    func testCRC32() {
        XCTAssertEqual(CRC32.checksum(Array("123456789".utf8)), 0xCBF4_3926)
    }

    func testLayoutRoundTripsAndFits() throws {
        let layout = try DiskLayout(totalBytes: 64 * GiB, macSizes: [21 * GiB, 22 * GiB])
        let parts = layout.gpt.partitions
        XCTAssertEqual(parts.map(\.name), ["Ventoy", "VTOYEFI", "USBMac3", "USBMac4"])
        XCTAssertEqual(parts[0].first, 2048)
        XCTAssertEqual(parts[1].last - parts[1].first + 1, 65536)
        XCTAssertEqual(parts[1].first % 8, 0)
        XCTAssertEqual(parts[2].sizeBytes, 21 * GiB)
        XCTAssertEqual(parts[3].sizeBytes, 22 * GiB)
        XCTAssertTrue(parts.dropFirst(2).allSatisfy { $0.first % 2048 == 0 })
        XCTAssertLessThanOrEqual(parts[3].last, layout.gpt.lastUsable)

        let entries = layout.gpt.entries()
        let crc = CRC32.checksum(entries)
        let primary = try GPT.parse(header: layout.gpt.header(backup: false, entriesCRC: crc), entries: entries)
        let backup = try GPT.parse(header: layout.gpt.header(backup: true, entriesCRC: crc), entries: entries)
        XCTAssertEqual(primary, layout.gpt)
        XCTAssertEqual(backup, layout.gpt)
    }

    func testNotEnoughSpace() {
        XCTAssertThrowsError(try DiskLayout(totalBytes: 16 * GiB, macSizes: [21 * GiB]))
        XCTAssertThrowsError(try DiskLayout(totalBytes: 8 * GiB, macSizes: []).freeSpace(isoBytes: 8 * GiB))
    }

    func testMacPartitionSize() throws {
        XCTAssertEqual(try macPartitionSize(appBytes: 15 * GiB), 21 * GiB)
        XCTAssertEqual(try macPartitionSize(appBytes: 19 * GiB + 1), 23 * GiB)
        XCTAssertThrowsError(try macPartitionSize(appBytes: 18 * GiB, overrideGiB: 16))
    }
}

final class MacCatalogTests: XCTestCase {
    func testParseListing() {
        let listing = """
        * Title: macOS Tahoe, Version: 26.7.5, Size: 17958692KiB, Build: 25G450, Deferred: NO
        * Title: macOS Sequoia, Version: 15.7.9, Size: 15289021KiB, Build: 24G830, Deferred: NO
        """
        let rows = MacInstaller.parse(listing)
        XCTAssertEqual(rows.map(\.version), ["26.7.5", "15.7.9"])
        XCTAssertEqual(rows[0].title, "macOS Tahoe")
        XCTAssertEqual(rows[1].build, "24G830")
        XCTAssertEqual(rows[0].sizeBytes, 17958692 * 1024)
        XCTAssertEqual(MacInstaller.families(rows).map(\.title), ["macOS Tahoe", "macOS Sequoia"])
    }

    func testPercent() {
        XCTAssertEqual(MacInstaller.percent(in: "Installing: 42.5%"), 42.5)
        XCTAssertNil(MacInstaller.percent(in: "Finding available software"))
    }
}

final class UpdaterVersionTests: XCTestCase {
    func testIsNewer() {
        XCTAssertTrue(ReleaseVersion.isNewer("1.2.0", than: "1.1.9"))
        XCTAssertFalse(ReleaseVersion.isNewer("1.2", than: "1.2.0"))
        XCTAssertFalse(ReleaseVersion.isNewer("0.9", than: "1.0"))
    }
}

/// Compares the Swift writer with a drive prepared by Ventoy's own installer.
/// Set VENTOY_REFERENCE_IMAGE (2 GiB, 512 MiB reserve, made by ventoy.sh in QEMU) and VENTOY_ARCHIVE.
final class VentoyReferenceTests: XCTestCase {
    func testMatchesOfficialInstaller() throws {
        let env = ProcessInfo.processInfo.environment
        guard let refPath = env["VENTOY_REFERENCE_IMAGE"], let archive = env["VENTOY_ARCHIVE"] else {
            throw XCTSkip("VENTOY_REFERENCE_IMAGE / VENTOY_ARCHIVE not set")
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let assets = try Ventoy.load(archive: URL(fileURLWithPath: archive), into: tmp)
        let ref = try FileHandle(forReadingFrom: URL(fileURLWithPath: refPath))
        let total = try ref.seekToEnd()
        XCTAssertEqual(total, 2 * GiB)

        // 511 MiB + 1 MiB slack per partition = Ventoy's 512 MiB reserve.
        let layout = try DiskLayout(totalBytes: total, macSizes: [511 * MiB])
        func read(_ offset: UInt64, _ count: Int) throws -> [UInt8] {
            try ref.seek(toOffset: offset)
            return [UInt8](try ref.read(upToCount: count) ?? Data())
        }
        let refHead = try read(0, 2048 * 512)
        let refGPT = try GPT.parse(header: Array(refHead[512..<1024]), entries: Array(refHead[1024..<1024 + 16384]))
        XCTAssertEqual(Array(refGPT.partitions.prefix(2)).map { [$0.first, $0.last, $0.attributes] },
                       Array(layout.gpt.partitions.prefix(2)).map { [$0.first, $0.last, $0.attributes] })
        XCTAssertEqual(refGPT.partitions.prefix(2).map(\.type), [.basicData, .basicData])
        XCTAssertEqual(refGPT.partitions.prefix(2).map(\.name), ["Ventoy", "VTOYEFI"])

        let writes = layout.writes(assets: assets, diskUUID: Array(refHead[384..<400]), signature: Array(refHead[440..<444]))
        let head = [UInt8](writes[0].data)
        XCTAssertEqual(Array(head[0..<512]), Array(refHead[0..<512]), "MBR differs")
        XCTAssertEqual(Array(head[34 * 512..<2048 * 512]), Array(refHead[34 * 512..<2048 * 512]), "core.img differs")

        let efiWrite = writes.first { $0.offset == layout.efi.first * 512 }!
        let refEFI = try read(layout.efi.first * 512, efiWrite.data.count)
        XCTAssertEqual([UInt8](efiWrite.data), refEFI, "VTOYEFI differs")
    }
}
