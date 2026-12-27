"""macOS disk discovery and guarded install operations."""
import hashlib
import plistlib
import re
import shutil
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
                check(partition_ids(parts) == partition_ids(target[1]), 'Разметка изменилась.')
            return parts
    raise ValueError('USB отключён или заменён.')


def describe(target):
    info, parts = target
    names = ', '.join(p.get('VolumeName') or p.get('Content', '?') for p in parts)
    return '{}  {}  {:.2f} ГБ  [{}]'.format(info['DeviceIdentifier'], info['MediaName'],
                                            info['TotalSize'] / 1e9, names)


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(4 * MIB), b''):
            h.update(chunk)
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
          and path.is_mount(), 'Не удалось проверить точку монтирования.')
    return path


def apple_tool(app):
    tool = app / 'Contents/Resources/createinstallmedia'
    check(tool.is_file() and not tool.is_symlink(), 'Нет createinstallmedia в ' + str(app))
    run('codesign', '--verify', '-R=anchor apple', str(tool))
    return str(tool)


def install(target, image, sizes, images, apps):
    dev = target[0]['DeviceIdentifier']
    spans = ranges(image)
    guard(target, True)
    print('\nБудут удалены ВСЕ данные на', describe(target))
    phrase = 'СТЕРЕТЬ ' + dev
    if input('Для записи введите «' + phrase + '» или Enter для отмены: ') != phrase:
        print('Отменено. Записи не было.')
        return
    run('sudo', '-v')
    guard(target, True)
    run('diskutil', 'unmountDisk', dev)
    raw = '/dev/r' + dev
    try:
        with image.open('rb') as f:
            for start, stop in spans:
                guard(target)
                f.seek(start)
                while start < stop:
                    data = f.read(min(stop - start, 8 * MIB))
                    check(data, 'Не удалось прочитать образ.')
                    run('sudo', 'dd', 'of=' + raw, 'bs=512', 'seek=' + str(start // 512),
                        'conv=notrunc', input=data)
                    start += len(data)
        run('sync')
    finally:
        guard(target)
        run('diskutil', 'mountDisk', dev)
    parts = guard(target)
    check([p['Size'] for p in parts] == sizes, 'Разметка не совпадает. Запись остановлена.')
    for n in range(3, len(sizes) + 1):
        p = guard(target)[n - 1]
        check(p['Content'] == 'Apple_HFS' and p['Size'] == sizes[n - 1],
              'Ожидался отдельный раздел macOS.')
        run('diskutil', 'eraseVolume', 'JHFS+', 'USBMac%d' % n, dev + 's%d' % n)
    check((mount(target, 2) / 'EFI/BOOT/BOOTX64.EFI').is_file(), 'Нет загрузчика Ventoy.')
    volume = mount(target, 1)
    for path, sha in images:
        print('Копирую и проверяю', path.name, flush=True)
        check(mount(target, 1) == volume, 'Изменился том Ventoy.')
        dest = volume / path.name
        with path.open('rb') as src, dest.open('xb') as out:
            shutil.copyfileobj(src, out, 4 * MIB)
        run('sync')
        check(digest(dest) == sha, 'Не совпадает SHA-256 копии ' + path.name)
    for n, app in enumerate(apps, 3):
        tool = apple_tool(app)
        path = mount(target, n)
        check(path.name == 'USBMac%d' % n, 'Неверный том для macOS.')
        run('sudo', tool, '--volume', str(path), '--nointeraction')
    run('sync')
    guard(target)
    run('diskutil', 'list', dev)
    run('diskutil', 'eject', dev)
    print('Готово. Флешку можно извлечь.')
