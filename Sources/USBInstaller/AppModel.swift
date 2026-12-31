import AppKit
import Foundation
import InstallerCore
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case working(title: String, detail: String, fraction: Double?)
        case finished(String)
        case failed(String)
    }

    @Published var images: [SourceImage] = []
    @Published var found: [URL] = []
    @Published var drives: [Drive] = []
    @Published var selectedDrive: Drive.ID?
    @Published var phase: Phase = .idle
    @Published var log: [String] = []
    @Published var message: String?

    @Published var catalog: [MacRelease] = []
    @Published var catalogLoading = false
    @Published var catalogError: String?
    @Published var downloading: [String: Double] = [:] // version -> progress

    var drive: Drive? { drives.first { $0.id == selectedDrive } }
    var isos: [SourceImage] { images.filter { $0.kind == .iso } }
    var apps: [SourceImage] { images.filter { $0.kind == .macOS } }
    var busy: Bool { if case .working = phase { return true } else { return false } }

    // MARK: Images

    func rescan() {
        Task.detached {
            let urls = ISO.scan()
            await MainActor.run { self.found = urls }
        }
    }

    func add(_ urls: [URL]) {
        for url in urls {
            Task.detached {
                do {
                    let image = try SourceImage.load(url)
                    await MainActor.run {
                        guard !self.images.contains(where: { $0.path == image.path }) else { return }
                        if self.images.contains(where: { $0.kind == .iso && $0.name.lowercased() == image.name.lowercased() }) {
                            self.message = "Another image is already named \(image.name)."
                            return
                        }
                        self.images.append(image)
                    }
                } catch {
                    await MainActor.run { self.message = error.localizedDescription }
                }
            }
        }
    }

    func remove(_ image: SourceImage) { images.removeAll { $0 == image } }

    // MARK: Drives

    func refreshDrives() {
        Task.detached {
            let list = (try? Disks.list()) ?? []
            await MainActor.run {
                self.drives = list
                if !list.contains(where: { $0.id == self.selectedDrive }) { self.selectedDrive = list.first?.id }
            }
        }
    }

    /// Re-scans drives every few seconds while the app is idle, so plugging a stick in shows up.
    func watchDrives() {
        Task {
            while true {
                if !busy { refreshDrives() }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    // MARK: Plan

    struct PlanSummary {
        let layout: DiskLayout?
        let free: UInt64?
        let error: String?
    }

    var plan: PlanSummary {
        guard let drive else { return PlanSummary(layout: nil, free: nil, error: nil) }
        do {
            let sizes = try apps.map { try macPartitionSize(appBytes: $0.size) }
            let layout = try DiskLayout(totalBytes: drive.totalSize, macSizes: sizes)
            let free = try layout.freeSpace(isoBytes: isos.reduce(0) { $0 + $1.size })
            return PlanSummary(layout: layout, free: free, error: nil)
        } catch {
            return PlanSummary(layout: nil, free: nil, error: error.localizedDescription)
        }
    }

    var canWrite: Bool { !busy && drive != nil && !images.isEmpty && plan.error == nil }

    // MARK: macOS catalog

    func loadCatalog() {
        guard !catalogLoading else { return }
        catalogLoading = true
        catalogError = nil
        Task.detached {
            do {
                let list = try MacInstaller.catalog()
                await MainActor.run { self.catalog = list; self.catalogLoading = false }
            } catch {
                await MainActor.run { self.catalogError = error.localizedDescription; self.catalogLoading = false }
            }
        }
    }

    func download(_ release: MacRelease) {
        guard downloading[release.version] == nil else { return }
        downloading[release.version] = 0
        Task.detached {
            do {
                let app = try MacInstaller.fetch(release) { p in
                    Task { @MainActor in self.downloading[release.version] = p }
                }
                await MainActor.run {
                    self.downloading[release.version] = nil
                    self.add([app])
                    self.rescan()
                }
            } catch {
                await MainActor.run {
                    self.downloading[release.version] = nil
                    self.message = error.localizedDescription
                }
            }
        }
    }

    // MARK: Write

    func write() {
        guard let drive, canWrite else { return }
        let isos = self.isos, apps = self.apps
        log = []
        phase = .working(title: "Preparing", detail: "", fraction: nil)
        Task.detached {
            do {
                try await self.runWrite(drive: drive, isos: isos, apps: apps)
            } catch {
                await MainActor.run { self.phase = .failed(error.localizedDescription) }
            }
            await MainActor.run { self.refreshDrives() }
        }
    }

    private nonisolated func set(_ phase: Phase) async { await MainActor.run { self.phase = phase } }

    private nonisolated func runWrite(drive: Drive, isos: [SourceImage], apps: [SourceImage]) async throws {
        // Sources must not live on the drive that is about to be erased.
        let targetVolumes = Set(Disks.volumes(of: drive))
        for image in isos + apps {
            if let m = Disks.mountPoint(of: URL(fileURLWithPath: image.path)), targetVolumes.contains(m) {
                throw InstallerError("Move \(image.name) off the target drive first.")
            }
        }

        await set(.working(title: "Downloading Ventoy \(Ventoy.version)", detail: "", fraction: 0))
        _ = try await Ventoy.assets { p in Task { await self.set(.working(title: "Downloading Ventoy \(Ventoy.version)", detail: "", fraction: p)) } }

        var files: [WritePlan.ISOFile] = []
        for (i, iso) in isos.enumerated() {
            let title = "Checksumming \(i + 1) of \(isos.count)"
            await set(.working(title: title, detail: iso.name, fraction: 0))
            let sum = try sha256(of: URL(fileURLWithPath: iso.path)) { done in
                Task { await self.set(.working(title: title, detail: iso.name, fraction: Double(done) / Double(max(iso.size, 1)))) }
            }
            files.append(.init(path: iso.path, sha256: sum, size: iso.size))
        }
        let macs = try apps.map { WritePlan.MacApp(path: $0.path, partitionSize: try macPartitionSize(appBytes: $0.size)) }
        let plan = WritePlan(drive: drive, isos: files, apps: macs)
        try plan.validate()

        let work = FileManager.default.temporaryDirectory.appendingPathComponent("usb-installer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let planURL = work.appendingPathComponent("plan.json")
        try JSONEncoder().encode(plan).write(to: planURL)
        try FileManager.default.copyItem(at: Ventoy.cacheDirectory.appendingPathComponent(Ventoy.archiveName),
                                         to: work.appendingPathComponent(Ventoy.archiveName))
        let logURL = work.appendingPathComponent("progress.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)

        await set(.working(title: "Waiting for administrator password", detail: "", fraction: nil))
        let result = try await Privileged.run(tool: Self.cliURL, arguments: ["write", planURL.path], log: logURL) { event in
            Task { @MainActor in self.apply(event) }
        }
        await set(.finished(result))
    }

    @MainActor private func apply(_ e: WriteEvent) {
        switch e.kind {
        case .stage:
            log.append(e.text)
            phase = .working(title: e.text, detail: "", fraction: nil)
        case .progress:
            if case let .working(title, _, _) = phase { phase = .working(title: title, detail: e.text, fraction: e.fraction) }
        case .log: log.append(e.text)
        case .done: phase = .finished(e.text)
        case .failed: phase = .failed(e.text)
        }
    }

    /// The CLI sits next to the app binary: Contents/MacOS in the bundle, or the SwiftPM build folder.
    nonisolated static var cliURL: URL {
        Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("usb-installer")
    }
}

/// Runs the write job as root through the standard macOS administrator prompt and follows its progress file.
enum Privileged {
    static func run(tool: URL, arguments: [String], log: URL, event: @escaping (WriteEvent) -> Void) async throws -> String {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let command = ([tool.path] + arguments).map(q).joined(separator: " ") + " > " + q(log.path) + " 2>&1"
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "do shell script \"\(escaped)\" with administrator privileges"]
        let err = Pipe()
        p.standardError = err
        try p.run()

        var offset: UInt64 = 0
        var partial = ""
        var terminal: WriteEvent?
        var diagnostic = ""
        func consume(_ line: String) {
            guard let e = WriteEvent.parse(line) else {
                if !line.isEmpty { diagnostic = line }
                return
            }
            switch e.kind {
            case .failed, .done: terminal = e
            default: event(e)
            }
        }
        func drain() {
            guard let h = try? FileHandle(forReadingFrom: log) else { return }
            defer { try? h.close() }
            try? h.seek(toOffset: offset)
            let data = h.readDataToEndOfFile()
            offset += UInt64(data.count)
            partial += String(decoding: data, as: UTF8.self)
            var lines = partial.components(separatedBy: "\n")
            partial = lines.removeLast()
            for line in lines { consume(line) }
        }
        while p.isRunning {
            drain()
            try await Task.sleep(for: .milliseconds(250))
        }
        drain()
        consume(partial)
        if let terminal {
            if terminal.kind == .failed { throw InstallerError(terminal.text) }
            if p.terminationStatus == 0 { return terminal.text }
        }
        let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        if p.terminationStatus != 0, message.contains("-128") { throw InstallerError("Cancelled. Nothing was written.") }
        let reason = diagnostic.isEmpty ? message.trimmingCharacters(in: .whitespacesAndNewlines) : diagnostic
        throw InstallerError(reason.isEmpty ? "Writing stopped before it finished." : reason)
    }
}
