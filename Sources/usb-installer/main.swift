import Foundation
import InstallerCore

// usb-installer --list                     removable USB drives
// usb-installer --check disk5 FILE...      plan only, no writes
// usb-installer write PLAN.json            (root) erase and write, JSON progress on stdout
// usb-installer simulate GiB OUT.img FILE...  full ISO flow on a disk image attached with hdiutil

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("Error: \(message)\n".utf8))
    exit(1)
}

func waitAsync<T>(_ body: @escaping () async throws -> T) throws -> T {
    var result: Result<T, Error>!
    let sem = DispatchSemaphore(value: 0)
    Task { result = await Result { try await body() }; sem.signal() }
    sem.wait()
    return try result.get()
}

extension Result where Failure == Error {
    init(catching body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}

func plan(drive: Drive, files: [String]) throws -> WritePlan {
    var isos: [WritePlan.ISOFile] = [], apps: [WritePlan.MacApp] = []
    for f in files {
        let image = try SourceImage.load(URL(fileURLWithPath: f))
        switch image.kind {
        case .iso:
            print("SHA-256  \(image.name)")
            isos.append(WritePlan.ISOFile(path: image.path, sha256: try sha256(of: URL(fileURLWithPath: image.path)), size: image.size))
        case .macOS:
            apps.append(WritePlan.MacApp(path: image.path, partitionSize: try macPartitionSize(appBytes: image.size)))
        }
    }
    let plan = WritePlan(drive: drive, isos: isos, apps: apps)
    try plan.validate()
    let layout = try DiskLayout(totalBytes: drive.totalSize, macSizes: apps.map(\.partitionSize))
    let free = try layout.freeSpace(isoBytes: isos.reduce(0) { $0 + $1.size })
    for i in isos { print(String(format: "  Ventoy  %6.2f GiB  %@", Double(i.size) / Double(GiB), URL(fileURLWithPath: i.path).lastPathComponent)) }
    for a in apps { print(String(format: "  macOS   %6.2f GiB  %@", Double(a.partitionSize) / Double(GiB), URL(fileURLWithPath: a.path).lastPathComponent)) }
    print(String(format: "Estimated free space: %.2f GiB", Double(free) / Double(GiB)))
    return plan
}

let args = Array(CommandLine.arguments.dropFirst())
do {
    switch args.first {
    case "--list", "list":
        let drives = try Disks.list()
        print(drives.isEmpty ? "No removable USB drives found." : drives.map(\.summary).joined(separator: "\n"))

    case "--check", "check":
        guard args.count >= 3 else { fail("usage: usb-installer --check diskN FILE...") }
        guard let drive = try Disks.list().first(where: { $0.identifier == args[1] }) else { fail("Drive unavailable or unsupported.") }
        print("Target: \(drive.summary)")
        _ = try plan(drive: drive, files: Array(args.dropFirst(2)))
        print("Check complete. No changes were made to the USB drive.")

    case "write":
        guard args.count == 2 else { fail("usage: usb-installer write PLAN.json") }
        guard getuid() == 0 else { fail("The write job must run as root.") }
        let emit: Writer.Emit = { event in print(event.line); fflush(stdout) }
        do {
            let plan = try JSONDecoder().decode(WritePlan.self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
            let assets = try Ventoy.load(archive: URL(fileURLWithPath: args[1]).deletingLastPathComponent()
                .appendingPathComponent(Ventoy.archiveName), into: FileManager.default.temporaryDirectory
                .appendingPathComponent("usb-installer-\(UUID().uuidString)"))
            try Writer(plan: plan, emit: emit).run(assets: assets)
        } catch {
            emit(WriteEvent(kind: .failed, text: error.localizedDescription))
            exit(1)
        }

    case "simulate":
        guard args.count >= 4, let gib = UInt64(args[1]), (2...2048).contains(gib) else {
            fail("usage: usb-installer simulate GiB OUT.img ISO...")
        }
        let out = URL(fileURLWithPath: args[2])
        guard !FileManager.default.fileExists(atPath: out.path) else { fail("\(out.path) already exists.") }
        FileManager.default.createFile(atPath: out.path, contents: nil)
        try FileHandle(forWritingTo: out).truncate(atOffset: gib * GiB)
        let attach = try Shell.plist("/usr/bin/hdiutil", ["attach", "-plist", "-nomount", "-imagekey",
                                                          "diskimage-class=CRawDiskImage", out.path])
        let entities = attach["system-entities"] as? [[String: Any]] ?? []
        guard let dev = entities.compactMap({ $0["dev-entry"] as? String }).min(by: { $0.count < $1.count }) else {
            fail("hdiutil did not attach the image.")
        }
        defer { _ = try? Shell.run("/usr/bin/hdiutil", ["detach", dev, "-force"]) }
        let id = String(dev.dropFirst("/dev/".count))
        let drive = Drive(identifier: id, treePath: "simulated", mediaName: "Disk image", totalSize: gib * GiB,
                          blockSize: 512, volumes: [], partitionIDs: [])
        let p = try plan(drive: drive, files: Array(args.dropFirst(3)))
        let assets = try waitAsync { try await Ventoy.assets() }
        try Writer(plan: p, simulated: true) { e in
            if e.kind != .progress { print("[\(e.kind.rawValue)] \(e.text)") }
        }.run(assets: assets)
        print("Image ready: \(out.path)")

    default:
        print("""
        USB Installer \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
          usb-installer --list
          usb-installer --check diskN FILE...
          usb-installer simulate GiB OUT.img ISO...
        """)
    }
} catch {
    fail(error.localizedDescription)
}
