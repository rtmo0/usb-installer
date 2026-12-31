import Compression
import CryptoKit
import Foundation

public enum Ventoy {
    public static let version = "1.1.19"
    public static let archiveName = "ventoy-\(version)-linux.tar.gz"
    public static let archiveURL = URL(string: "https://github.com/ventoy/Ventoy/releases/download/v\(version)/\(archiveName)")!
    /// From the release's sha256.txt.
    public static let archiveSHA256 = "7eaa775fc5ecaef75ee81b5f0e98c976560db8e1d4032190ea8d70144da1e4a9"

    public static var cacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("usb-installer/ventoy-\(version)", isDirectory: true)
    }

    /// Downloads (once) and verifies the official Ventoy release, then returns its boot components.
    public static func assets(progress: @escaping (Double) -> Void = { _ in }) async throws -> VentoyAssets {
        let fm = FileManager.default
        let dir = cacheDirectory
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let archive = dir.appendingPathComponent(archiveName)
        if !fm.fileExists(atPath: archive.path) || (try? sha256(of: archive)) != archiveSHA256 {
            try? fm.removeItem(at: archive)
            let temp = try await Downloader.download(archiveURL, progress: progress)
            guard try sha256(of: temp) == archiveSHA256 else {
                try? fm.removeItem(at: temp)
                throw InstallerError("Ventoy download failed the SHA-256 check.")
            }
            try fm.moveItem(at: temp, to: archive)
        }
        return try load(archive: archive, into: dir)
    }

    public static func load(archive: URL, into dir: URL) throws -> VentoyAssets {
        try check(try sha256(of: archive) == archiveSHA256, "Ventoy archive failed the SHA-256 check.")
        let root = "ventoy-\(version)"
        let members = ["\(root)/boot/boot.img", "\(root)/boot/core.img.xz", "\(root)/ventoy/ventoy.disk.img.xz"]
        let extract = dir.appendingPathComponent("extract", isDirectory: true)
        try? FileManager.default.removeItem(at: extract)
        try FileManager.default.createDirectory(at: extract, withIntermediateDirectories: true)
        try Shell.run("/usr/bin/tar", ["-xzf", archive.path, "-C", extract.path] + members)
        let file = { (name: String) in try Data(contentsOf: extract.appendingPathComponent(name)) }
        let assets = try VentoyAssets(bootImage: file(members[0]), core: try XZ.decompress(file(members[1])),
                                      efiImage: try XZ.decompress(file(members[2])), version: version)
        try? FileManager.default.removeItem(at: extract)
        return assets
    }
}

/// xz decoding through Apple's Compression framework (COMPRESSION_LZMA reads the .xz container).
public enum XZ {
    public static func decompress(_ data: Data) throws -> Data {
        var output = Data()
        let filter = try OutputFilter(.decompress, using: .lzma) { chunk in
            if let chunk { output.append(chunk) }
        }
        var index = 0
        while index < data.count {
            let end = min(index + 1 << 20, data.count)
            try filter.write(data[index..<end])
            index = end
        }
        try filter.finalize()
        return output
    }
}

public func sha256(of url: URL, progress: ((UInt64) -> Void)? = nil) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    var done: UInt64 = 0
    while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
        hasher.update(data: chunk)
        done += UInt64(chunk.count)
        progress?(done)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}
