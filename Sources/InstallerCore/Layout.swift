import Foundation

/// Byte ranges to put on the drive. The first range is written last so that a drive interrupted
/// mid-write never looks like a valid Ventoy disk.
public struct DiskWrite: Equatable {
    public let offset: UInt64
    public let data: Data
}

/// The files Ventoy's own installer (`VentoyWorker.sh`, GPT mode) copies to the drive.
public struct VentoyAssets {
    public static let coreSectors = 2014
    public static let efiSectors: UInt64 = 65536

    public let bootImage: Data  // boot/boot.img, 512 bytes
    public let core: Data       // boot/core.img.xz, decompressed
    public let efiImage: Data   // ventoy/ventoy.disk.img.xz, decompressed: the 32 MiB VTOYEFI partition
    public let version: String

    public init(bootImage: Data, core: Data, efiImage: Data, version: String) throws {
        try check(bootImage.count == 512, "Ventoy boot.img must be 512 bytes.")
        try check(core.count >= 34 * 512 && core.count <= 2047 * 512, "Unexpected Ventoy core.img size.")
        try check(efiImage.count == Int(Self.efiSectors * sectorSize), "Unexpected Ventoy EFI image size.")
        self.bootImage = bootImage
        self.core = core
        self.efiImage = efiImage
        self.version = version
    }
}

/// Ventoy GPT layout with extra HFS+ partitions after VTOYEFI, one per macOS installer.
/// Partition 1 "Ventoy" (exFAT, ISO files), 2 "VTOYEFI", 3… "USBMac3"….
public struct DiskLayout: Equatable {
    public let gpt: GPT
    public var ventoy: GPTPartition { gpt.partitions[0] }
    public var efi: GPTPartition { gpt.partitions[1] }
    public var macPartitions: [GPTPartition] { Array(gpt.partitions.dropFirst(2)) }

    /// Mirrors format_ventoy_disk_gpt from Ventoy's ventoy_lib.sh, with the reserve holding macOS partitions.
    public init(totalBytes: UInt64, macSizes: [UInt64]) throws {
        try check(totalBytes % sectorSize == 0, "Invalid device size.")
        try check(macSizes.allSatisfy { $0 % MiB == 0 && $0 >= 256 * MiB }, "macOS partition sizes must be whole MiB.")
        let n = totalBytes / sectorSize
        let reserveMB = macSizes.isEmpty ? 0 : (macSizes.reduce(0, +) / MiB + UInt64(macSizes.count))
        let efiSectors = VentoyAssets.efiSectors
        let fixed = reserveMB > 0 ? reserveMB * 2048 + 33 + efiSectors + 1 : efiSectors + 34
        try check(n >= fixed + GiB / sectorSize, "Not enough space. Remove an image or choose a larger drive.")
        var part1End = n - fixed
        var part2Start = part1End + 1
        let mod = part2Start % 8
        if mod > 0 { part1End -= mod; part2Start = part1End + 1 }
        var parts = [
            GPTPartition(type: .basicData, unique: .random(), first: 2048, last: part1End, attributes: 0, name: "Ventoy"),
            GPTPartition(type: .basicData, unique: .random(), first: part2Start, last: part2Start + efiSectors - 1,
                         attributes: 0x8000_0000_0000_0000, name: "VTOYEFI"),
        ]
        var cursor = (parts[1].last + 1 + 2047) / 2048 * 2048
        for (i, size) in macSizes.enumerated() {
            let last = cursor + size / sectorSize - 1
            parts.append(GPTPartition(type: .appleHFS, unique: .random(), first: cursor, last: last, attributes: 0,
                                      name: "USBMac\(i + 3)"))
            cursor = (last + 1 + 2047) / 2048 * 2048
        }
        let gpt = GPT(totalSectors: n, partitions: parts)
        try gpt.validate()
        self.gpt = gpt
    }

    /// Free bytes on the Ventoy partition after the ISO files, leaving room for exFAT metadata.
    public func freeSpace(isoBytes: UInt64) throws -> UInt64 {
        let usable = ventoy.sizeBytes
        try check(usable >= isoBytes + 256 * MiB, "Not enough space. Remove an image or choose a larger drive.")
        return usable - isoBytes - 256 * MiB
    }

    /// Every write needed to lay out the drive. Formatting the partitions happens afterwards with newfs.
    public func writes(assets: VentoyAssets, diskUUID: [UInt8] = randomBytes(16), signature: [UInt8] = randomBytes(4)) -> [DiskWrite] {
        let entries = gpt.entries()
        let crc = CRC32.checksum(entries)

        // Sector 0: Ventoy MBR boot code with a protective 0xEE entry. Sectors 1-33: primary GPT.
        // Sectors 34-2047: GRUB core (the stage the boot code jumps to; byte 92 points it at sector 34).
        var head = [UInt8](repeating: 0, count: 2048 * 512)
        head.replaceSubrange(0..<446, with: assets.bootImage.prefix(446))
        head[92] = 0x22
        head.replaceSubrange(384..<400, with: diskUUID)
        head.replaceSubrange(440..<444, with: signature)
        head.replaceSubrange(446..<454, with: [0x00, 0x00, 0x01, 0x00, 0xEE, 0xFE, 0xFF, 0xFF])
        head.put(UInt32(1), at: 454)
        head.put(UInt32(min(gpt.totalSectors - 1, 0xFFFF_FFFF)), at: 458)
        head[510] = 0x55
        head[511] = 0xAA
        head.replaceSubrange(512..<1024, with: gpt.header(backup: false, entriesCRC: crc))
        head.replaceSubrange(1024..<1024 + entries.count, with: entries)
        let core = assets.core.prefix(VentoyAssets.coreSectors * 512) // dd count=2014 in VentoyWorker.sh
        head.replaceSubrange(34 * 512..<34 * 512 + core.count, with: core)
        head[17908] = 0x23

        let wipe = Data(count: Int(MiB))
        var out: [DiskWrite] = [DiskWrite(offset: 0, data: Data(head))]
        out.append(DiskWrite(offset: ventoy.first * sectorSize, data: wipe))
        out.append(DiskWrite(offset: efi.first * sectorSize, data: assets.efiImage))
        for p in macPartitions { out.append(DiskWrite(offset: p.first * sectorSize, data: wipe)) }
        let backup = entries + gpt.header(backup: true, entriesCRC: crc)
        out.append(DiskWrite(offset: (gpt.totalSectors - 33) * sectorSize, data: Data(backup)))
        return out
    }
}

public func randomBytes(_ count: Int) -> [UInt8] {
    var g = SystemRandomNumberGenerator()
    return (0..<count).map { _ in UInt8.random(in: 0...255, using: &g) }
}

/// Partition size for a macOS installer app: its size plus 3 GiB, at least 21 GiB (as before).
public func macPartitionSize(appBytes: UInt64, overrideGiB: UInt64? = nil) throws -> UInt64 {
    let gib = overrideGiB ?? max(21, (appBytes + GiB - 1) / GiB + 3)
    try check(gib >= 16 && gib * GiB > appBytes + GiB, "The macOS partition is too small.")
    return gib * GiB
}
