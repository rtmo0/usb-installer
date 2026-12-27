"""Generate GPT entries only on a temporary Ventoy disk image."""
import os
import struct
import uuid
import zlib

MIB = 1024 ** 2
GIB = 1024 ** 3
HFS = uuid.UUID('48465300-0000-11aa-aa11-00306543ecac').bytes_le


def check(ok, message):
    if not ok:
        raise ValueError(message)


def capacity(size, iso_bytes, mac_sizes):
    # Leave space for the boot partition, exFAT metadata and cluster rounding.
    reserve = sum(mac_sizes)
    free = size - reserve - iso_bytes - 256 * MIB
    check(free >= 0 and size - reserve >= GIB,
          'Not enough space. Remove an image or choose a larger drive.')
    return free


def read_table(f, lba):
    f.seek(lba * 512)
    header = bytearray(f.read(512))
    check(header[:8] == b'EFI PART' and struct.unpack_from('<I', header, 12)[0] == 92,
          'Expected a standard GPT header.')
    crc = struct.unpack_from('<I', header, 16)[0]
    struct.pack_into('<I', header, 16, 0)
    check(zlib.crc32(header[:92]) == crc, 'GPT header checksum failed.')
    pos, count, width, crc = struct.unpack_from('<QIII', header, 72)
    check((count, width) == (128, 128) and pos == (2 if lba == 1 else lba - 32),
          'Unexpected GPT geometry.')
    f.seek(pos * 512)
    table = bytearray(f.read(16384))
    check(zlib.crc32(table) == crc, 'GPT partition table checksum failed.')
    return header, pos, table


def bounds(table, i):
    return struct.unpack_from('<QQ', table, i * 128 + 32)


def finish(path, mac_sizes):
    check(path.is_file() and not path.is_symlink(), 'Expected a regular disk image file.')
    last = path.stat().st_size // 512 - 1
    with path.open('r+b') as f:
        primary = read_table(f, 1)
        backup = read_table(f, last)
        table = primary[2]
        check(table == backup[2] and not any(table[256:]), 'Ventoy partition tables do not match.')
        start, end = bounds(table, 0)
        efi, efi_end = bounds(table, 1)
        check(start == 2048 and end + 1 == efi and efi_end - efi == 65535
              and start < end and efi_end < last - 32, 'Invalid Ventoy partition boundaries.')
        f.seek(start * 512 + 3)
        check(f.read(8) == b'EXFAT   ', 'The Ventoy partition is not exFAT.')
        cursor = ((efi_end + 2048) // 2048) * 2048
        for i, size in enumerate(mac_sizes, 2):
            # Leave alignment slack and the backup GPT at the end of the disk.
            stop = cursor + size // 512 - 4096 - 1
            check(cursor < stop < last - 32 and i < 128, 'The macOS partition does not fit.')
            struct.pack_into('<16s16sQQQ72s', table, 128 * i, HFS, uuid.uuid4().bytes_le,
                             cursor, stop, 0, ('USBMac%d' % i).encode('utf-16le'))
            cursor = stop + 1
        for lba, (header, pos, _) in [(last, backup), (1, primary)]:
            struct.pack_into('<I', header, 88, zlib.crc32(table))
            struct.pack_into('<I', header, 16, zlib.crc32(header[:92]))
            f.seek(pos * 512)
            f.write(table)
            f.seek(lba * 512)
            f.write(header)
        for lba in (1, last):
            check(read_table(f, lba)[2] == table, 'GPT verification failed.')
    return [(b - a + 1) * 512 for a, b in
            (bounds(table, i) for i in range(len(mac_sizes) + 2))]


def ranges(path):
    # Transfer every allocated extent including the backup header. Write LBA 0 last.
    with path.open('rb') as f:
        end = path.stat().st_size
        spans = []
        offset = 0
        while offset < end:
            start = os.lseek(f.fileno(), offset, os.SEEK_DATA)
            offset = os.lseek(f.fileno(), start, os.SEEK_HOLE)
            check(start % 512 == offset % 512 == 0 and start < offset <= end,
                  'Cannot read the disk image extents.')
            if spans and start - spans[-1][1] <= MIB:
                spans[-1] = (spans[-1][0], offset)
            else:
                spans.append((start, offset))
        check(spans[0][0] == 0 and spans[-1][1] == end, 'Both GPT copies are required.')
        return list(reversed(spans))
