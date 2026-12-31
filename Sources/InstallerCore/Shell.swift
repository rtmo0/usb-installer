import Foundation

public enum Shell {
    /// Runs a tool and returns stdout. Throws with the tool's output when it exits non-zero.
    @discardableResult
    public static func run(_ path: String, _ args: [String], timeout: TimeInterval? = nil) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        try p.run()
        var data = Data(), errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async { data = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        group.enter()
        DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        if let timeout {
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
        }
        p.waitUntilExit()
        group.wait()
        guard p.terminationStatus == 0 else {
            let text = String(decoding: errData.isEmpty ? data : errData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw InstallerError("\(URL(fileURLWithPath: path).lastPathComponent) failed: \(text)")
        }
        return data
    }

    /// Runs a tool, forwarding each output line as it arrives.
    public static func stream(_ path: String, _ args: [String], line: @escaping (String) -> Void) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        var buffer = Data()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            guard !chunk.isEmpty else { return }
            buffer.append(chunk)
            while let i = buffer.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                let text = String(decoding: buffer[buffer.startIndex..<i], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...i)
                if !text.trimmingCharacters(in: .whitespaces).isEmpty { line(text) }
            }
        }
        try p.run()
        p.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil
        guard p.terminationStatus == 0 else {
            throw InstallerError("\(URL(fileURLWithPath: path).lastPathComponent) exited with status \(p.terminationStatus).")
        }
    }

    public static func plist(_ path: String, _ args: [String]) throws -> [String: Any] {
        let data = try run(path, args)
        guard let obj = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw InstallerError("Unexpected output from \(path).")
        }
        return obj
    }
}

/// URLSession download with progress; returns a file in a private temporary folder.
public enum Downloader {
    public static func download(_ url: URL, progress: @escaping (Double) -> Void) async throws -> URL {
        let delegate = ProgressDelegate(progress)
        let (temp, response) = try await URLSession.shared.download(from: url, delegate: delegate)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw InstallerError("Download failed: \(url.lastPathComponent) (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)).")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("usb-installer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.moveItem(at: temp, to: dest)
        return dest
    }

    private final class ProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let progress: (Double) -> Void
        init(_ progress: @escaping (Double) -> Void) { self.progress = progress }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            if totalBytesExpectedToWrite > 0 { progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
        }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    }
}
