import Foundation

public let MiB: UInt64 = 1 << 20
public let GiB: UInt64 = 1 << 30
public let sectorSize: UInt64 = 512

public struct InstallerError: Error, LocalizedError, CustomStringConvertible, Equatable {
    public let description: String
    public init(_ description: String) { self.description = description }
    public var errorDescription: String? { description }
}

@inline(__always) func check(_ ok: Bool, _ message: @autoclosure () -> String) throws {
    if !ok { throw InstallerError(message()) }
}

public enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func checksum<C: Collection>(_ bytes: C) -> UInt32 where C.Element == UInt8 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in bytes { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}

public struct GUID: Equatable, Hashable {
    public var bytes: [UInt8] // mixed-endian on-disk form

    public init(_ string: String) {
        let u = UUID(uuidString: string)!.uuid
        let b = [u.0, u.1, u.2, u.3, u.4, u.5, u.6, u.7, u.8, u.9, u.10, u.11, u.12, u.13, u.14, u.15]
        bytes = [b[3], b[2], b[1], b[0], b[5], b[4], b[7], b[6]] + b[8...]
    }

    public init(bytes: [UInt8]) { self.bytes = bytes }

    public static func random() -> GUID { GUID(UUID().uuidString) }

    public static let basicData = GUID("EBD0A0A2-B9E5-4433-87C0-68B6B72699C7")
    public static let appleHFS = GUID("48465300-0000-11AA-AA11-00306543ECAC")
}

public struct GPTPartition: Equatable {
    public var type: GUID
    public var unique: GUID
    public var first: UInt64
    public var last: UInt64
    public var attributes: UInt64
    public var name: String

    public var sizeBytes: UInt64 { (last - first + 1) * sectorSize }
}

extension Array where Element == UInt8 {
    mutating func put<T: FixedWidthInteger>(_ value: T, at offset: Int) {
        var v = value.littleEndian
        for i in 0..<MemoryLayout<T>.size { self[offset + i] = UInt8(truncatingIfNeeded: v); v >>= 8 }
    }

    func get<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T {
        var v: T = 0
        for i in (0..<MemoryLayout<T>.size).reversed() { v = (v << 8) | T(truncatingIfNeeded: self[offset + i]) }
        return v
    }
}

/// Builds and parses GUID partition tables with 128 entries of 128 bytes, the layout Ventoy uses.
public struct GPT: Equatable {
    public static let entryCount = 128
    public static let entrySize = 128
    public static let tableSectors: UInt64 = 32 // 128 * 128 / 512

    public var totalSectors: UInt64
    public var diskGUID: GUID
    public var partitions: [GPTPartition]

    public var firstUsable: UInt64 { 2 + Self.tableSectors }
    public var lastUsable: UInt64 { totalSectors - 2 - Self.tableSectors }

    public init(totalSectors: UInt64, diskGUID: GUID = .random(), partitions: [GPTPartition]) {
        self.totalSectors = totalSectors
        self.diskGUID = diskGUID
        self.partitions = partitions
    }

    public func entries() -> [UInt8] {
        var t = [UInt8](repeating: 0, count: Self.entryCount * Self.entrySize)
        for (i, p) in partitions.enumerated() {
            let o = i * Self.entrySize
            t.replaceSubrange(o..<o + 16, with: p.type.bytes)
            t.replaceSubrange(o + 16..<o + 32, with: p.unique.bytes)
            t.put(p.first, at: o + 32)
            t.put(p.last, at: o + 40)
            t.put(p.attributes, at: o + 48)
            for (j, unit) in p.name.utf16.prefix(36).enumerated() { t.put(unit, at: o + 56 + j * 2) }
        }
        return t
    }

    /// One 512-byte header. `backup` selects the copy stored in the last sector.
    public func header(backup: Bool, entriesCRC: UInt32) -> [UInt8] {
        var h = [UInt8](repeating: 0, count: 512)
        h.replaceSubrange(0..<8, with: Array("EFI PART".utf8))
        h.put(UInt32(0x0001_0000), at: 8)
        h.put(UInt32(92), at: 12)
        let me: UInt64 = backup ? totalSectors - 1 : 1
        let other: UInt64 = backup ? 1 : totalSectors - 1
        h.put(me, at: 24)
        h.put(other, at: 32)
        h.put(firstUsable, at: 40)
        h.put(lastUsable, at: 48)
        h.replaceSubrange(56..<72, with: diskGUID.bytes)
        h.put(backup ? totalSectors - 1 - Self.tableSectors : UInt64(2), at: 72)
        h.put(UInt32(Self.entryCount), at: 80)
        h.put(UInt32(Self.entrySize), at: 84)
        h.put(entriesCRC, at: 88)
        h.put(CRC32.checksum(h[0..<92]), at: 16)
        return h
    }

    public func validate() throws {
        try check(totalSectors > 34 * 2 + 2048, "The drive is too small.")
        var previous: UInt64 = firstUsable - 1
        for p in partitions {
            try check(p.first > previous && p.first <= p.last && p.last <= lastUsable,
                      "Partitions overlap or do not fit on the drive.")
            previous = p.last
        }
        try check(partitions.count <= Self.entryCount, "Too many partitions.")
    }

    /// Parses a primary (LBA 1) or backup header together with its entries, verifying both checksums.
    public static func parse(header h: [UInt8], entries t: [UInt8]) throws -> GPT {
        try check(h.count >= 92 && Array(h[0..<8]) == Array("EFI PART".utf8) && h.get(UInt32.self, at: 12) == 92,
                  "Expected a standard GPT header.")
        var copy = Array(h[0..<92])
        copy.put(UInt32(0), at: 16)
        try check(CRC32.checksum(copy) == h.get(UInt32.self, at: 16), "GPT header checksum failed.")
        try check(h.get(UInt32.self, at: 80) == 128 && h.get(UInt32.self, at: 84) == 128, "Unexpected GPT geometry.")
        try check(t.count == 16384 && CRC32.checksum(t) == h.get(UInt32.self, at: 88), "GPT partition table checksum failed.")
        let me = h.get(UInt64.self, at: 24), other = h.get(UInt64.self, at: 32)
        let total = max(me, other) + 1
        var parts: [GPTPartition] = []
        for i in 0..<entryCount {
            let o = i * entrySize
            let type = Array(t[o..<o + 16])
            if type.allSatisfy({ $0 == 0 }) { continue }
            var units: [UInt16] = []
            for j in 0..<36 {
                let u = t.get(UInt16.self, at: o + 56 + j * 2)
                if u == 0 { break }
                units.append(u)
            }
            parts.append(GPTPartition(type: GUID(bytes: type), unique: GUID(bytes: Array(t[o + 16..<o + 32])),
                                      first: t.get(UInt64.self, at: o + 32), last: t.get(UInt64.self, at: o + 40),
                                      attributes: t.get(UInt64.self, at: o + 48),
                                      name: String(decoding: units, as: UTF16.self)))
        }
        return GPT(totalSectors: total, diskGUID: GUID(bytes: Array(h[56..<72])), partitions: parts)
    }
}
