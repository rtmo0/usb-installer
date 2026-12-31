"""macOS disk discovery and guarded install operations."""
import hashlib
import plistlib
import re
import sys
import time
import subprocess as sp
from pathlib import Path

from layout import MIB, check, ranges


def disk(action, *args):
    return plistlib.loads(sp.check_output(['/usr/sbin/diskutil', action, '-plist', *args]))


def eligible(info):
    return (re.fullmatch(r'disk[0-9]+', info.get('DeviceIdentifier', '')) is not None
            and info.get('Internal') is False and info.get('WholeDisk') is True
            and info.get('Removable') is True and info.get('Writable') is True
            and info.get('BusProtocol') == 'USB' and info.get('DeviceBlockSize') == 512
            and info.get('VirtualOrPhysical') == 'Physical' and info.get('DeviceTreePath')
            and 0 < info.get('TotalSize', 0) <= 2 ** 41)


def devices():
    result = []
    for drive in disk('list', 'external', 'physical')['AllDisksAndPartitions']:
        info = disk('info', drive['DeviceIdentifier'])
        if eligible(info):
            result.append((info, drive.get('Partitions', [])))
    return result


def fingerprint(info):
    return tuple(info[k] for k in ('DeviceIdentifier', 'DeviceTreePath', 'MediaName',
                                   'TotalSize', 'DeviceBlockSize'))


def partition_ids(parts):
    return [(p.get('DiskUUID'), p.get('VolumeUUID'), p['Size'], p.get('Content'))
            for p in parts]


def guard(target, initial=False):
    for info, parts in devices():
        if fingerprint(info) == fingerprint(target[0]):
            if initial:
                check(partition_ids(parts) == partition_ids(target[1]), 'The partition layout changed.')
            return parts
    raise ValueError('The USB drive was disconnected or replaced.')


def describe(target):
    info, parts = target
    names = ', '.join(p.get('VolumeName') or p.get('Content', '?') for p in parts)
    return '{}  {}  {:.2f} GB  [{}]'.format(info['DeviceIdentifier'], info['MediaName'],
                                            info['TotalSize'] / 1e9, names)


def transfer(path, consume, stage):
    total = path.stat().st_size
    done = 0
    start = last = time.monotonic()
    if stage:
        print(f'{stage}   0%', end='\r' if sys.stdout.isatty() else '\n', flush=True)
    with path.open('rb') as src:
        for chunk in iter(lambda: src.read(4 * MIB), b''):
            consume(chunk)
            done += len(chunk)
            if not stage:
                continue
            now = time.monotonic()
            if now - last >= 0.5 or done == total:
                speed = done / MIB / max(now - start, 0.001)
                remaining = max(total - done, 0) / MIB / speed
                print(f'{stage} {done * 100 // max(total, 1):3}%  '
                      f'{done/MIB:7.0f}/{total/MIB:.0f} MiB  {speed:6.1f} MiB/s  '
                      f'ETA {int(remaining)//60:02}:{int(remaining)%60:02}   ',
                      end='\r' if sys.stdout.isatty() and done < total else '\n', flush=True)
                last = now


def digest(path, stage=None):
    h = hashlib.sha256()
    transfer(path, h.update, stage)
    return h.hexdigest()


def run(*args, **kw):
    sp.run(args, check=True, **kw)


def mount(target, n):
    guard(target)
    dev = target[0]['DeviceIdentifier']
    part = dev + 's' + str(n)
    run('diskutil', 'mount', part)
    info = disk('info', part)
    path = Path(info.get('MountPoint') or '/')
    check(info.get('ParentWholeDisk') == dev and path.parent == Path('/Volumes')
          and path.is_mount(), 'Cannot verify the mount point.')
    return path


def has_mac_image(app):
    support = app / 'Contents/SharedSupport'
    payloads = (support / 'SharedSupport.dmg', support / 'InstallESD.dmg')
    return any(p.is_file() and not p.is_symlink() and p.stat().st_size > 0 for p in payloads)


def apple_tool(app):
    tool = app / 'Contents/Resources/createinstallmedia'
    check(tool.is_file() and not tool.is_symlink(), 'Missing createinstallmedia in ' + str(app))
    check(has_mac_image(app),
          f'Incomplete macOS installer: {app.name}. Missing or empty installation image in '
          'Contents/SharedSupport. Get a full installer from Apple before writing.')
    run('codesign', '--verify', '-R=anchor apple', str(tool))
    return str(tool)


# Only the fixed writer runs as root. The parent validates the drive and reads
# the image. Keep the device open across gaps so macOS cannot claim it again.
_RAW_WRITER = """
import sys
source = sys.stdin.buffer
with open(sys.argv[1], 'r+b', buffering=0) as disk:
    while True:
        header = source.readline()
        if header == b'done\\n':
            break
        offset, size = map(int, header.split())
        if offset < 0 or offset % 512 or size % 512 or not 0 < size <= 8388608:
            raise ValueError('Invalid disk write range')
        data = source.read(size)
        if len(data) != size:
            raise EOFError('Incomplete disk image block')
        disk.seek(offset)
        if disk.write(data) != size:
            raise IOError('Short USB write')
"""


def write_extents(target, image, spans):
    raw = '/dev/r' + target[0]['DeviceIdentifier']
    guard(target, True)
    command = ('sudo', '-n', '/usr/bin/python3', '-I', '-S', '-c', _RAW_WRITER, raw)
    with image.open('rb') as f, sp.Popen(command, stdin=sp.PIPE) as writer:
        with writer.stdin as stream:
            for start, stop in spans:
                guard(target)
                f.seek(start)
                while start < stop:
                    size = min(stop - start, 8 * MIB)
                    data = f.read(size)
                    check(len(data) == size, 'Cannot read the disk image.')
                    stream.write(f'{start} {size}\n'.encode('ascii'))
                    stream.write(data)
                    start += size
            stream.write(b'done\n')
        check(writer.wait() == 0, 'Writing the USB layout failed.')


def install(target, image, sizes, images, apps):
    dev = target[0]['DeviceIdentifier']
    spans = ranges(image)
    guard(target, True)
    print('\nWARNING: All partitions and files will be erased on', describe(target))
    print(f'Ready: {len(images)} ISO files, {len(apps)} macOS installers.')
    while True:
        answer = input(f'Erase {dev} and write now? [yes / no] > ').strip().lower()
        if answer == 'yes':
            break
        if answer in ('no', 'n', 'q'):
            print('Cancelled. Nothing was written.')
            return
        print('Type yes to write or no to cancel. Your selection is saved for this prompt.')
    run('sudo', '-v')
    guard(target, True)
    run('diskutil', 'unmountDisk', dev)
    try:
        write_extents(target, image, spans)
        run('sync')
    finally:
        guard(target)
        run('diskutil', 'mountDisk', dev)
    parts = guard(target)
    check([p['Size'] for p in parts] == sizes, 'Unexpected partition layout. Stopping.')
    for n in range(3, len(sizes) + 1):
        p = guard(target)[n - 1]
        check(p['Content'] == 'Apple_HFS' and p['Size'] == sizes[n - 1],
              'Expected a dedicated macOS partition.')
        run('diskutil', 'eraseVolume', 'JHFS+', 'USBMac%d' % n, dev + 's%d' % n)
    check((mount(target, 2) / 'EFI/BOOT/BOOTX64.EFI').is_file(), 'Ventoy bootloader not found.')
    volume = mount(target, 1)
    for index, (path, sha) in enumerate(images, 1):
        print(f'[{index}/{len(images)}] {path.name}', flush=True)
        check(mount(target, 1) == volume, 'The Ventoy volume changed.')
        dest = volume / path.name
        with dest.open('xb') as out:
            transfer(path, out.write, 'Copying')
        print('Flushing writes to USB...', flush=True)
        run('sync')
        check(digest(dest, 'Verifying') == sha, 'SHA-256 mismatch for ' + path.name)
        print('SHA-256 verified.', flush=True)
    for n, app in enumerate(apps, 3):
        tool = apple_tool(app)
        path = mount(target, n)
        check(path.name == 'USBMac%d' % n, 'Unexpected macOS target volume.')
        run('sudo', tool, '--volume', str(path), '--nointeraction')
    run('sync')
    guard(target)
    run('diskutil', 'list', dev)
    run('diskutil', 'eject', dev)
    print('Done. You can unplug the USB drive.')
