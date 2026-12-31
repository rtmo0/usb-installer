import Foundation

/// A removable USB drive as reported by `diskutil info -plist`.
public struct Drive: Codable, Equatable, Identifiable, Hashable {
    public var id: String { identifier }
    public let identifier: String     // disk5
    public let treePath: String
    public let mediaName: String
    public let totalSize: UInt64
    public let blockSize: UInt64
    public var volumes: [String]
    public var partitionIDs: [String]

    public init(identifier: String, treePath: String, mediaName: String, totalSize: UInt64, blockSize: UInt64,
                volumes: [String], partitionIDs: [String]) {
        self.identifier = identifier
        self.treePath = treePath
        self.mediaName = mediaName
        self.totalSize = totalSize
        self.blockSize = blockSize
        self.volumes = volumes
        self.partitionIDs = partitionIDs
    }

    public struct Fingerprint: Codable, Equatable, Hashable {
        public let identifier: String, treePath: String, mediaName: String, totalSize: UInt64, blockSize: UInt64
    }

    public var fingerprint: Fingerprint {
        Fingerprint(identifier: identifier, treePath: treePath, mediaName: mediaName, totalSize: totalSize, blockSize: blockSize)
    }

    public var summary: String {
        let names = volumes.isEmpty ? "" : "  [\(volumes.joined(separator: ", "))]"
        return String(format: "%@  %@  %.2f GB%@", identifier, mediaName, Double(totalSize) / 1e9, names)
    }
}

public enum Disks {
    /// Only writable, removable, physical USB drives with 512-byte sectors up to 2 TiB.
    public static func eligible(_ info: [String: Any]) -> Bool {
        let id = info["DeviceIdentifier"] as? String ?? ""
        let total = (info["TotalSize"] as? NSNumber)?.uint64Value ?? 0
        return id.range(of: #"^disk[0-9]+$"#, options: .regularExpression) != nil
            && info["Internal"] as? Bool == false && info["WholeDisk"] as? Bool == true
            && info["Removable"] as? Bool == true && info["Writable"] as? Bool == true
            && info["BusProtocol"] as? String == "USB"
            && (info["DeviceBlockSize"] as? NSNumber)?.intValue == 512
            && info["VirtualOrPhysical"] as? String == "Physical"
            && !(info["DeviceTreePath"] as? String ?? "").isEmpty
            && total > 0 && total <= 1 << 41
    }

    public static func drive(info: [String: Any], partitions: [[String: Any]]) -> Drive {
        Drive(identifier: info["DeviceIdentifier"] as? String ?? "",
              treePath: info["DeviceTreePath"] as? String ?? "",
              mediaName: info["MediaName"] as? String ?? "USB",
              totalSize: (info["TotalSize"] as? NSNumber)?.uint64Value ?? 0,
              blockSize: (info["DeviceBlockSize"] as? NSNumber)?.uint64Value ?? 0,
              volumes: partitions.map { ($0["VolumeName"] as? String) ?? ($0["Content"] as? String) ?? "?" },
              partitionIDs: partitions.map { p in
                  ["DiskUUID", "VolumeUUID", "Size", "Content"].map { "\(p[$0] ?? "")" }.joined(separator: "|")
              })
    }

    public static func list() throws -> [Drive] {
        let all = try Shell.plist("/usr/sbin/diskutil", ["list", "-plist", "external", "physical"])
        var result: [Drive] = []
        for entry in all["AllDisksAndPartitions"] as? [[String: Any]] ?? [] {
            guard let id = entry["DeviceIdentifier"] as? String else { continue }
            let info = try Shell.plist("/usr/sbin/diskutil", ["info", "-plist", id])
            if eligible(info) { result.append(drive(info: info, partitions: entry["Partitions"] as? [[String: Any]] ?? [])) }
        }
        return result
    }

    /// Re-reads the drive and stops if it was swapped, or (when `layout` is true) repartitioned.
    @discardableResult
    public static func guardDrive(_ target: Drive, layout: Bool = false, list: () throws -> [Drive] = Disks.list) throws -> Drive {
        guard let now = try list().first(where: { $0.fingerprint == target.fingerprint }) else {
            throw InstallerError("The USB drive was disconnected or replaced.")
        }
        if layout { try check(now.partitionIDs == target.partitionIDs, "The partition layout changed.") }
        return now
    }

    /// Mount point of a volume, for refusing sources that live on the target drive.
    public static func mountPoint(of url: URL) -> String? {
        (try? url.resourceValues(forKeys: [.volumeURLKey]))?.volume?.path
    }

    public static func volumes(of drive: Drive) -> [String] {
        let info = (try? Shell.plist("/usr/sbin/diskutil", ["list", "-plist", drive.identifier])) ?? [:]
        let parts = (info["AllDisksAndPartitions"] as? [[String: Any]])?.first?["Partitions"] as? [[String: Any]] ?? []
        return parts.compactMap { $0["MountPoint"] as? String }
    }
}
