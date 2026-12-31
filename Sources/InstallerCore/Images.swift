import Foundation

public enum ImageKind: String, Codable { case iso, macOS }

/// A source the user picked: a bootable ISO for Ventoy, or a full macOS installer app.
public struct SourceImage: Codable, Equatable, Hashable, Identifiable {
    public var id: String { path }
    public let path: String
    public let kind: ImageKind
    public let size: UInt64
    public var name: String { URL(fileURLWithPath: path).lastPathComponent }

    public init(path: String, kind: ImageKind, size: UInt64) {
        self.path = path
        self.kind = kind
        self.size = size
    }

    public static func load(_ url: URL) throws -> SourceImage {
        let url = url.resolvingSymlinksInPath()
        switch url.pathExtension.lowercased() {
        case "iso":
            try ISO.validate(url)
            let size = (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(UInt64.init) ?? 0
            return SourceImage(path: url.path, kind: .iso, size: size)
        case "app":
            try MacInstaller.validate(url)
            return SourceImage(path: url.path, kind: .macOS, size: MacInstaller.size(of: url))
        default:
            throw InstallerError("Choose an ISO file or a macOS installer app.")
        }
    }
}

public enum ISO {
    /// ISO 9660 or UDF volume descriptors at sectors 16-31.
    public static func validate(_ url: URL) throws {
        try check(url.pathExtension.lowercased() == "iso", "ISO file not found: \(url.path)")
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: 16 * 2048)
        let data = try handle.read(upToCount: 16 * 2048) ?? Data()
        let found = stride(from: 0, to: data.count, by: 2048).contains { o in
            guard o + 6 <= data.count else { return false }
            let tag = String(decoding: data[(data.startIndex + o + 1)..<(data.startIndex + o + 6)], as: UTF8.self)
            return ["CD001", "BEA01", "NSR02", "NSR03"].contains(tag)
        }
        try check(found, "ISO/UDF signature missing: \(url.lastPathComponent)")
    }

    public static let localFolders: [URL] = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [home.appendingPathComponent("Downloads")]
    }()

    /// ISO files and macOS installers found in Downloads and /Applications.
    public static func scan() -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        for dir in localFolders {
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.lowercased().hasSuffix(".iso") {
                out.append(dir.appendingPathComponent(name))
            }
        }
        out += MacInstaller.installedApps()
        return out
    }
}
