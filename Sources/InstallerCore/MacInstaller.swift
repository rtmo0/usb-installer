import Foundation

/// A full macOS installer offered by Apple's software update catalog.
public struct MacRelease: Equatable, Hashable, Identifiable {
    public var id: String { version }
    public let title: String    // macOS Sequoia
    public let version: String  // 15.7.9
    public let build: String
    public let sizeBytes: UInt64

    public var major: String { String(version.split(separator: ".").first ?? "") }
    public var versionParts: [Int] { version.split(separator: ".").map { Int($0) ?? 0 } }
}

public enum MacInstaller {
    // MARK: Catalog

    /// Parses `softwareupdate --list-full-installers`.
    public static func parse(_ listing: String) -> [MacRelease] {
        let pattern = #"Title: (.*?), Version: ([0-9.]+), Size: ([0-9]+)KiB, Build: ([0-9A-Za-z]+)"#
        let re = try! NSRegularExpression(pattern: pattern)
        let ns = listing as NSString
        return re.matches(in: listing, range: NSRange(location: 0, length: ns.length)).map { m in
            MacRelease(title: ns.substring(with: m.range(at: 1)), version: ns.substring(with: m.range(at: 2)),
                       build: ns.substring(with: m.range(at: 4)),
                       sizeBytes: (UInt64(ns.substring(with: m.range(at: 3))) ?? 0) * 1024)
        }
    }

    /// Every full installer Apple offers for this Mac, newest first.
    public static func catalog() throws -> [MacRelease] {
        let out: Data
        do {
            out = try Shell.run("/usr/sbin/softwareupdate", ["--list-full-installers"], timeout: 120)
        } catch {
            throw InstallerError("Apple's catalog is unavailable. Check your connection and try again.")
        }
        let rows = parse(String(decoding: out, as: UTF8.self))
        try check(!rows.isEmpty, "Apple returned no available installers.")
        return rows.sorted { $0.versionParts.lexicographicallyPrecedes($1.versionParts) }.reversed()
    }

    /// Groups releases by family ("macOS Tahoe") in catalog order.
    public static func families(_ releases: [MacRelease]) -> [(title: String, releases: [MacRelease])] {
        var order: [String] = []
        var map: [String: [MacRelease]] = [:]
        for r in releases {
            if map[r.title] == nil { order.append(r.title) }
            map[r.title, default: []].append(r)
        }
        return order.map { ($0, map[$0]!) }
    }

    /// Downloads a full installer into /Applications. Reports progress 0...1.
    public static func fetch(_ release: MacRelease, progress: @escaping (Double) -> Void) throws -> URL {
        let before = Set(installedApps())
        try Shell.stream("/usr/sbin/softwareupdate",
                         ["--fetch-full-installer", "--full-installer-version", release.version]) { line in
            if let p = percent(in: line) { progress(p / 100) }
        }
        let apps = installedApps()
        let name = "Install \(release.title).app"
        if let app = apps.first(where: { $0.lastPathComponent == name }) { return app }
        let fresh = apps.filter { !before.contains($0) && hasPayload($0) }
        try check(fresh.count == 1, "No unique full installer found for \(release.title) after download.")
        return fresh[0]
    }

    static func percent(in line: String) -> Double? {
        guard let r = line.range(of: #"([0-9]+(\.[0-9]+)?)%"#, options: .regularExpression) else { return nil }
        return Double(line[r].dropLast())
    }

    // MARK: Local apps

    public static func installedApps() -> [URL] {
        let dir = URL(fileURLWithPath: "/Applications")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.hasPrefix("Install macOS") && $0.hasSuffix(".app") }.sorted()
            .map { dir.appendingPathComponent($0) }
    }

    public static func hasPayload(_ app: URL) -> Bool {
        let support = app.appendingPathComponent("Contents/SharedSupport")
        return ["SharedSupport.dmg", "InstallESD.dmg"].contains { name in
            let url = support.appendingPathComponent(name)
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            return values?.isRegularFile == true && values?.isSymbolicLink != true && (values?.fileSize ?? 0) > 0
        }
    }

    public static func tool(_ app: URL) -> URL { app.appendingPathComponent("Contents/Resources/createinstallmedia") }

    /// Rejects stubs without the installation image and tools not signed by Apple.
    public static func validate(_ app: URL, verifySignature: Bool = true) throws {
        let tool = tool(app)
        let values = try? tool.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        try check(values?.isRegularFile == true && values?.isSymbolicLink != true,
                  "Missing createinstallmedia in \(app.path)")
        try check(hasPayload(app), "Incomplete macOS installer: \(app.lastPathComponent). Missing or empty installation "
                  + "image in Contents/SharedSupport. Get a full installer from Apple before writing.")
        if verifySignature {
            do { try Shell.run("/usr/bin/codesign", ["--verify", "-R=anchor apple", tool.path]) } catch {
                throw InstallerError("createinstallmedia in \(app.lastPathComponent) is not signed by Apple.")
            }
        }
    }

    public static func size(of app: URL) -> UInt64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let e = FileManager.default.enumerator(at: app, includingPropertiesForKeys: keys) else { return 0 }
        var total: UInt64 = 0
        for case let url as URL in e {
            let v = try? url.resourceValues(forKeys: Set(keys))
            if v?.isRegularFile == true, v?.isSymbolicLink != true { total += UInt64(v?.fileSize ?? 0) }
        }
        return total
    }
}
