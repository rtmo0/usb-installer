import Darwin
import Foundation

/// Everything the privileged writer needs. The app saves it as JSON and the root job re-checks it.
public struct WritePlan: Codable, Equatable {
    public struct ISOFile: Codable, Equatable {
        public let path: String, sha256: String, size: UInt64
        public init(path: String, sha256: String, size: UInt64) { self.path = path; self.sha256 = sha256; self.size = size }
    }
    public struct MacApp: Codable, Equatable {
        public let path: String, partitionSize: UInt64
        public init(path: String, partitionSize: UInt64) { self.path = path; self.partitionSize = partitionSize }
    }

    public var drive: Drive
    public var isos: [ISOFile]
    public var apps: [MacApp]

    public init(drive: Drive, isos: [ISOFile], apps: [MacApp]) {
        self.drive = drive
        self.isos = isos
        self.apps = apps
    }

    public func validate() throws {
        let names = isos.map { URL(fileURLWithPath: $0.path).lastPathComponent.lowercased() }
        try check(Set(names).count == names.count, "Duplicate image names. Choose files with distinct names.")
        try check(!isos.isEmpty || !apps.isEmpty, "Choose at least one image.")
        try check(isos.allSatisfy { $0.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil },
                  "Invalid checksum in the plan.")
    }
}

/// Progress lines exchanged between the root job and the app (one JSON object per line).
public struct WriteEvent: Codable, Equatable {
    public enum Kind: String, Codable { case stage, progress, log, done, failed }
    public let kind: Kind
    public var text: String = ""
    public var fraction: Double = 0

    public init(kind: Kind, text: String = "", fraction: Double = 0) {
        self.kind = kind
        self.text = text
        self.fraction = fraction
    }

    public var line: String { String(decoding: try! JSONEncoder().encode(self), as: UTF8.self) }
    public static func parse(_ line: String) -> WriteEvent? { try? JSONDecoder().decode(WriteEvent.self, from: Data(line.utf8)) }
}

public final class Writer {
    public typealias Emit = (WriteEvent) -> Void
    let plan: WritePlan
    let emit: Emit
    /// For tests and simulation: a whole-disk device made by `hdiutil attach` instead of a USB drive.
    let simulated: Bool

    public init(plan: WritePlan, simulated: Bool = false, emit: @escaping Emit) {
        self.plan = plan
        self.simulated = simulated
        self.emit = emit
    }

    private var disk: String { plan.drive.identifier }
    private func stage(_ s: String) { emit(WriteEvent(kind: .stage, text: s)) }
    private func progress(_ f: Double, _ s: String = "") { emit(WriteEvent(kind: .progress, text: s, fraction: min(max(f, 0), 1))) }
    private func log(_ s: String) { emit(WriteEvent(kind: .log, text: s)) }
    private func guardDrive(layout: Bool = false) throws {
        if !simulated { try Disks.guardDrive(plan.drive, layout: layout) }
    }

    /// Shared by the standalone CLI and the app's administrator-only write mode.
    public static func runPlan(at path: String) -> Int32 {
        guard getuid() == 0 else {
            print(WriteEvent(kind: .failed, text: "The write job must run as root.").line)
            return 1
        }
        let emit: Writer.Emit = { event in print(event.line); fflush(stdout) }
        do {
            let plan = try JSONDecoder().decode(WritePlan.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
            let assets = try Ventoy.load(archive: URL(fileURLWithPath: path).deletingLastPathComponent()
                .appendingPathComponent(Ventoy.archiveName), into: FileManager.default.temporaryDirectory
                .appendingPathComponent("usb-installer-\(UUID().uuidString)"))
            try Writer(plan: plan, emit: emit).run(assets: assets)
            return 0
        } catch {
            emit(WriteEvent(kind: .failed, text: error.localizedDescription))
            return 1
        }
    }

    public func run(assets: VentoyAssets) throws {
        try plan.validate()
        let layout = try DiskLayout(totalBytes: plan.drive.totalSize, macSizes: plan.apps.map(\.partitionSize))
        _ = try layout.freeSpace(isoBytes: plan.isos.reduce(0) { $0 + $1.size })
        for app in plan.apps { try MacInstaller.validate(URL(fileURLWithPath: app.path)) }

        stage("Preparing the drive")
        try guardDrive(layout: true)
        try Shell.run("/usr/sbin/diskutil", ["unmountDisk", "force", disk])
        try writeLayout(layout.writes(assets: assets))
        try guardDrive()
        try waitForPartitions(count: layout.gpt.partitions.count)

        stage("Formatting partitions")
        let cluster = plan.drive.totalSize > 32 * GiB ? 131072 : 32768
        try Shell.run("/sbin/newfs_exfat", ["-v", "Ventoy", "-b", String(cluster), "/dev/r\(disk)s1"])
        for (i, _) in plan.apps.enumerated() {
            let n = i + 3
            try Shell.run("/sbin/newfs_hfs", ["-J", "-v", "USBMac\(n)", "/dev/r\(disk)s\(n)"])
        }

        let volume = try mount(partition: 1)
        for (i, iso) in plan.isos.enumerated() {
            try guardDrive()
            stage("Copying \(i + 1) of \(plan.isos.count): \(URL(fileURLWithPath: iso.path).lastPathComponent)")
            let dest = volume.appendingPathComponent(URL(fileURLWithPath: iso.path).lastPathComponent)
            try copy(URL(fileURLWithPath: iso.path), to: dest, size: iso.size)
            stage("Verifying \(dest.lastPathComponent)")
            let sum = try sha256(of: dest) { done in self.progress(Double(done) / Double(max(iso.size, 1)), "Verifying") }
            try check(sum == iso.sha256, "SHA-256 mismatch for \(dest.lastPathComponent).")
            log("SHA-256 verified: \(dest.lastPathComponent)")
        }

        for (i, app) in plan.apps.enumerated() {
            try guardDrive()
            let n = i + 3
            let url = URL(fileURLWithPath: app.path)
            stage("Creating macOS installer \(i + 1) of \(plan.apps.count): \(url.deletingPathExtension().lastPathComponent)")
            let target = try mount(partition: n)
            try check(target.lastPathComponent == "USBMac\(n)", "Unexpected macOS target volume.")
            try Shell.stream(MacInstaller.tool(url).path, ["--volume", target.path, "--nointeraction"]) { line in
                if let p = MacInstaller.percent(in: line) { self.progress(p / 100, "createinstallmedia") } else { self.log(line) }
            }
        }

        stage("Finishing")
        sync()
        try guardDrive()
        if !simulated { try Shell.run("/usr/sbin/diskutil", ["eject", disk]) }
        emit(WriteEvent(kind: .done, text: "Done. You can unplug the USB drive."))
    }

    /// Writes through the raw device, the boot sector last.
    func writeLayout(_ writes: [DiskWrite]) throws {
        let path = "/dev/r\(disk)"
        let fd = open(path, O_RDWR)
        if fd < 0 && (errno == EPERM || errno == EACCES) {
            throw InstallerError("macOS denied access to \(path). In System Settings → Privacy & Security, check USB Installer’s access to removable volumes under Files & Folders and Full Disk Access. Quit and reopen USB Installer. No data was written.")
        }
        try check(fd >= 0, "Cannot open \(path): \(String(cString: strerror(errno)))")
        defer { close(fd) }
        let ordered = Array(writes.dropFirst()) + writes.prefix(1)
        let total = ordered.reduce(0) { $0 + $1.data.count }
        var done = 0
        for w in ordered {
            try check(w.offset % sectorSize == 0 && w.data.count % Int(sectorSize) == 0, "Unaligned disk write.")
            var offset = 0
            while offset < w.data.count {
                let size = min(w.data.count - offset, 4 << 20)
                let written = w.data.withUnsafeBytes { raw in
                    pwrite(fd, raw.baseAddress! + offset, size, off_t(w.offset) + off_t(offset))
                }
                try check(written == size, "Short USB write: \(String(cString: strerror(errno)))")
                offset += size
                done += size
                progress(Double(done) / Double(total), "Writing Ventoy")
            }
        }
        try check(fsync(fd) == 0, "Flushing the USB drive failed.")
    }

    func waitForPartitions(count: Int) throws {
        for _ in 0..<30 {
            _ = try? Shell.run("/usr/sbin/diskutil", ["list", disk])
            if FileManager.default.fileExists(atPath: "/dev/\(disk)s\(count)") { return }
            Thread.sleep(forTimeInterval: 1)
        }
        throw InstallerError("macOS did not detect the new partitions.")
    }

    func mount(partition n: Int) throws -> URL {
        let part = "\(disk)s\(n)"
        try Shell.run("/usr/sbin/diskutil", ["mount", part])
        let info = try Shell.plist("/usr/sbin/diskutil", ["info", "-plist", part])
        let point = info["MountPoint"] as? String ?? ""
        try check(info["ParentWholeDisk"] as? String == disk && point.hasPrefix("/Volumes/"), "Cannot verify the mount point.")
        return URL(fileURLWithPath: point)
    }

    func copy(_ src: URL, to dest: URL, size: UInt64) throws {
        try check(!FileManager.default.fileExists(atPath: dest.path), "\(dest.lastPathComponent) already exists on the drive.")
        try check(FileManager.default.createFile(atPath: dest.path, contents: nil), "Cannot create \(dest.lastPathComponent).")
        let input = try FileHandle(forReadingFrom: src)
        let output = try FileHandle(forWritingTo: dest)
        defer { try? input.close(); try? output.close() }
        var done: UInt64 = 0
        let start = Date()
        while let chunk = try input.read(upToCount: 8 << 20), !chunk.isEmpty {
            try output.write(contentsOf: chunk)
            done += UInt64(chunk.count)
            let speed = Double(done) / Double(MiB) / max(Date().timeIntervalSince(start), 0.001)
            progress(Double(done) / Double(max(size, 1)), String(format: "%.0f / %.0f MiB  %.1f MiB/s",
                                                                  Double(done) / Double(MiB), Double(size) / Double(MiB), speed))
        }
        try output.synchronize()
        try check(done == size, "\(src.lastPathComponent) changed while copying.")
    }
}
