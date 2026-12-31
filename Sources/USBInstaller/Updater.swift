import AppKit
import CryptoKit
import Foundation
import InstallerCore

/// Self-update from GitHub Releases, the same scheme as Bridge.
///
/// CI publishes `USBInstaller.zip` and `USBInstaller.zip.sha256` for every `v*` tag. The app finds the
/// latest tag through the github.com redirect (not rate-limited like the REST API), downloads and
/// verifies the zip in a work folder, swaps the bundle in place and relaunches.
@MainActor
final class Updater: NSObject, ObservableObject {
    struct Release: Equatable {
        let version: String
        var notes: String
        let zipURL: URL
        let checksumURL: URL
        let page: URL
    }

    enum State: Equatable {
        case idle, checking, upToDate
        case available(Release)
        case downloading(Release, Double)
        case installing
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    static let autoCheckKey = "AutoCheckUpdates"
    static let assetName = "USBInstaller.zip"

    static var repository: String {
        Bundle.main.object(forInfoDictionaryKey: "UpdateRepository") as? String ?? "rtmo0/usb-installer"
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    /// Only a real .app bundle can replace itself; `swift run` builds cannot.
    static var canInstall: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    private nonisolated static let workPrefix = "USBInstaller-update-"
    private var timer: Timer?

    func start() {
        UserDefaults.standard.register(defaults: [Self.autoCheckKey: true])
        Task.detached { Self.removeLeftovers() }
        if UserDefaults.standard.bool(forKey: Self.autoCheckKey) { check(userInitiated: false) }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
            Task { @MainActor in
                if UserDefaults.standard.bool(forKey: Self.autoCheckKey) { self.check(userInitiated: false) }
            }
        }
    }

    private nonisolated static func removeLeftovers() {
        let tmp = FileManager.default.temporaryDirectory
        for name in (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? [] where name.hasPrefix(workPrefix) {
            try? FileManager.default.removeItem(at: tmp.appendingPathComponent(name))
        }
    }

    // MARK: Check

    func check(userInitiated: Bool) {
        switch state {
        case .checking, .downloading, .installing: return
        default: break
        }
        state = .checking
        Task {
            do {
                let release = try await Self.latest()
                if ReleaseVersion.isNewer(release.version, than: Self.currentVersion) {
                    state = .available(release)
                    if userInitiated { prompt(release) }
                } else {
                    state = userInitiated ? .upToDate : .idle
                }
            } catch {
                state = userInitiated ? .failed(error.localizedDescription) : .idle
            }
        }
    }

    static func latest() async throws -> Release {
        var request = URLRequest(url: URL(string: "https://github.com/\(repository)/releases/latest")!)
        request.httpMethod = "HEAD"
        request.setValue("USBInstaller-Updater", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        let (_, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        let final = http?.url?.absoluteString ?? ""
        guard http?.statusCode == 200, let tag = ReleaseVersion.tag(fromReleaseURL: final) else {
            throw InstallerError(final.hasSuffix("/releases") ? "No releases published yet."
                                 : "GitHub answered with status \(http?.statusCode ?? 0).")
        }
        let base = "https://github.com/\(repository)/releases/download/\(tag)"
        var release = Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, notes: "",
                              zipURL: URL(string: "\(base)/\(assetName)")!,
                              checksumURL: URL(string: "\(base)/\(assetName).sha256")!,
                              page: URL(string: "https://github.com/\(repository)/releases/tag/\(tag)")!)
        // Release notes come from the REST API; when it is rate-limited, update without them.
        var notes = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)/releases/tags/\(tag)")!)
        notes.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        notes.setValue("USBInstaller-Updater", forHTTPHeaderField: "User-Agent")
        notes.timeoutInterval = 8
        if let (data, _) = try? await URLSession.shared.data(for: notes),
           let body = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["body"] as? String {
            release.notes = body
        }
        return release
    }

    // MARK: Install

    func prompt(_ release: Release) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "USB Installer \(release.version) is available"
        let notes = release.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        alert.informativeText = "You have \(Self.currentVersion)." + (notes.isEmpty ? "" : "\n\n" + String(notes.prefix(600)))
        alert.addButton(withTitle: Self.canInstall ? "Install and Restart" : "Open Release Page")
        alert.addButton(withTitle: "Later")
        if Self.canInstall { alert.addButton(withTitle: "Release Notes") }
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if Self.canInstall { install(release) } else { NSWorkspace.shared.open(release.page) }
        case .alertThirdButtonReturn: NSWorkspace.shared.open(release.page)
        default: break
        }
    }

    func install(_ release: Release) {
        state = .downloading(release, 0)
        Task {
            do {
                let zip = try await Downloader.download(release.zipURL) { p in
                    Task { @MainActor in self.state = .downloading(release, p) }
                }
                let dir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(Self.workPrefix)\(release.version)-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let app = try await Task.detached { try Self.verify(zip: zip, checksum: release.checksumURL, into: dir) }.value
                state = .installing
                try Self.replaceAndRelaunch(with: app, workDir: dir)
            } catch {
                state = .failed("Update failed: \(error.localizedDescription)")
            }
        }
    }

    nonisolated static func verify(zip: URL, checksum: URL, into dir: URL) throws -> URL {
        let expected = String(decoding: try Data(contentsOf: checksum), as: UTF8.self)
            .split(whereSeparator: \.isWhitespace).first.map(String.init)?.lowercased() ?? ""
        let actual = SHA256.hash(data: try Data(contentsOf: zip)).map { String(format: "%02x", $0) }.joined()
        guard expected == actual else { throw InstallerError("Checksum mismatch: the download is corrupted.") }
        try Shell.run("/usr/bin/ditto", ["-x", "-k", zip.path, dir.path])
        try? FileManager.default.removeItem(at: zip)
        let app = dir.appendingPathComponent("USB Installer.app")
        guard let bundle = Bundle(url: app), bundle.bundleIdentifier == Bundle.main.bundleIdentifier else {
            throw InstallerError("The downloaded archive does not contain USB Installer.")
        }
        try Shell.run("/usr/bin/codesign", ["--verify", "--deep", app.path])
        return app
    }

    /// A detached shell waits for this process to exit, swaps the bundle, reopens it and removes the work folder.
    static func replaceAndRelaunch(with newApp: URL, workDir: URL) throws {
        let current = Bundle.main.bundleURL
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let script = """
        while /bin/kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do /bin/sleep 0.2; done
        /bin/rm -rf \(q(current.path)) && /usr/bin/ditto \(q(newApp.path)) \(q(current.path)) \
          && /usr/bin/xattr -dr com.apple.quarantine \(q(current.path)) 2>/dev/null
        /usr/bin/touch \(q(current.path))
        /usr/bin/open \(q(current.path))
        /bin/rm -rf \(q(workDir.path))
        """
        let process = Process()
        if FileManager.default.isWritableFile(atPath: current.deletingLastPathComponent().path) {
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", script]
        } else {
            let escaped = script.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", "do shell script \"\(escaped)\" with administrator privileges"]
        }
        try process.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
    }
}
