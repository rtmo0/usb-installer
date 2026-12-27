"""Interactive multiboot USB builder for macOS."""
import argparse
import os
import re
import shutil
import subprocess as sp
import sys
import tempfile
from pathlib import Path
from urllib.parse import unquote, urlsplit

from disks import apple_tool, describe, devices, digest, install, run
from layout import GIB, MIB, capacity, check, finish

HERE = Path(__file__).resolve().parent
DOWNLOADS = Path.home() / 'Downloads'
CACHE = Path.home() / 'Library/Caches/usb-installer'
LIVE = 'ventoy-1.1.19-livecd.iso'
URL = 'https://github.com/ventoy/Ventoy/releases/download/v1.1.19/' + LIVE
SHA = '3ef9d79c62c266f1eaadcd992b7c60fd77f2ec317e47a1fe1ad5359eb8685cc3'


def menu(prompt, names):
    print('\n' + prompt)
    for i, name in enumerate(names, 1):
        print('  %2d  %s' % (i, name))
    while True:
        answer = input('Номер (q — выход) › ').strip()
        if answer.lower() == 'q':
            raise KeyboardInterrupt
        if answer.isdecimal() and 1 <= int(answer) <= len(names):
            return int(answer) - 1
        print('Выберите один из номеров списка.')


def iso_name(url):
    u = urlsplit(url)
    name = unquote(u.path.rsplit('/', 1)[-1])
    check(u.scheme == 'https' and u.hostname and not u.username
          and re.fullmatch(r'[\w][\w .()+-]*\.iso', name, re.I),
          'Нужна прямая HTTPS-ссылка на файл .iso.')
    return name


def validate_iso(path):
    check(path.is_file() and path.suffix.lower() == '.iso', 'Не найден ISO: ' + str(path))
    with path.open('rb') as f:
        f.seek(16 * 2048)
        check(any(f.read(2048)[1:6] in (b'CD001', b'BEA01', b'NSR02', b'NSR03')
                  for _ in range(16)), 'Нет сигнатуры ISO/UDF: ' + path.name)


def download(url, sha):
    name = iso_name(url)
    check(re.fullmatch('[a-fA-F0-9]{64}', sha), 'Нужен SHA-256 из 64 символов.')
    folder = CACHE / sha.lower()
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    dest = folder / name
    if not dest.exists():
        with tempfile.TemporaryDirectory(dir=folder) as temp:
            path = Path(temp) / name
            print('Загрузка', name, flush=True)
            run('curl', '-q', '--fail', '--location', '--proto', '=https',
                '--proto-redir', '=https', '--retry', '2', '--progress-bar',
                '--output', str(path), url)
            check(digest(path) == sha.lower(), 'SHA-256 не совпал. Загрузка удалена.')
            validate_iso(path)
            path.replace(dest)
    else:
        check(digest(dest) == sha.lower(), 'Повреждён файл в кэше: ' + str(dest))
    return dest


def fetch_mac():
    listing = sp.check_output(['softwareupdate', '--list-full-installers'], text=True)
    rows = re.findall(r'Title: (.*?), Version: ([0-9.]+),', listing)
    check(rows, 'Apple не вернула доступных установщиков.')
    title, version = rows[menu('Установщики Apple', [a + '  ' + b for a, b in rows])]
    run('softwareupdate', '--fetch-full-installer', '--full-installer-version', version)
    apps = list(Path('/Applications').glob('Install macOS*.app'))
    check(apps, 'Укажите путь к загруженному .app вручную.')
    return apps[menu('Выберите загруженный установщик ' + title, [p.name for p in apps])]


def select():
    selected = []
    while True:
        print('\nВыбрано:', ', '.join(p.name for p in selected) or 'пока пусто')
        action = menu('Образы', ['Из Загрузок или Программ', 'Указать путь к ISO или .app',
                                  'Скачать ISO по HTTPS', 'Скачать macOS у Apple',
                                  'Убрать из списка', 'Перейти к выбору диска'])
        try:
            if action == 5:
                check(selected, 'Сначала добавьте хотя бы один образ.')
                return selected
            if action == 4:
                if selected:
                    selected.pop(menu('Убрать', [p.name for p in selected]))
                continue
            if action == 0:
                paths = sorted(p for p in DOWNLOADS.glob('*') if p.suffix.lower() == '.iso'
                               and p.name != LIVE)
                paths += sorted(Path('/Applications').glob('Install macOS*.app'))
                check(paths, 'Подходящие файлы не найдены.')
                for i, p in enumerate(paths, 1):
                    print('  %2d  %s' % (i, p.name))
                raw = input('Номера через пробел или Enter для возврата › ')
                choices = [int(x) for x in raw.replace(',', ' ').split()]
                check(all(1 <= i <= len(paths) for i in choices), 'Неверный номер.')
                for i in choices:
                    if paths[i-1] not in selected:
                        selected.append(paths[i-1])
                continue
            if action == 1:
                path = Path(input('Путь › ').strip().strip('"').strip("'")).expanduser()
                check(path.is_absolute() and path.exists(), 'Нужен полный путь к файлу.')
            elif action == 2:
                url = input('Ссылка на ISO › ').strip()
                iso_name(url)
                path = download(url, input('SHA-256 издателя › ').strip())
            else:
                path = fetch_mac()
            check(path.suffix.lower() in ('.iso', '.app'), 'Поддерживаются ISO и .app.')
            check(path.resolve() not in [p.resolve() for p in selected], 'Образ уже выбран.')
            selected.append(path)
        except (ValueError, OSError, sp.CalledProcessError) as err:
            print('Не удалось добавить образ:', err)


def build(folder, size, mac_sizes):
    check(shutil.which('qemu-system-x86_64'), 'Не найден qemu-system-x86_64.')
    live = DOWNLOADS / LIVE
    if not live.is_file():
        live = download(URL, SHA)
    else:
        check(digest(live) == SHA, 'Не совпадает SHA-256 Ventoy LiveCD.')
    path = folder / 'stick.raw'
    with path.open('xb') as f:
        f.truncate(size)
    print('Готовлю Ventoy в QEMU на временном диске…', flush=True)
    run('/bin/sh', str(HERE / 'ventoy.sh'), str(live), str(size // 512),
        str(sum(mac_sizes)), cwd=folder, timeout=180)
    with (folder / 'status.raw').open('rb') as f:
        check(f.read(3) == b'OK\n', 'Ventoy не подтвердил установку в QEMU.')
    return path, finish(path, mac_sizes)


def main():
    parser = argparse.ArgumentParser(prog='usb-installer.sh', description='USB Installer • macOS / Ventoy')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--list', action='store_true', help='список USB-дисков')
    mode.add_argument('--check', action='store_true', help='проверить план без записи на USB')
    mode.add_argument('--simulate', type=int, metavar='GiB',
                      help='собрать временную разметку без USB')
    parser.add_argument('--disk', help='идентификатор из --list, например disk5')
    parser.add_argument('--mac-gib', type=int, help='размер раздела для каждой macOS в ГиБ')
    parser.add_argument('files', nargs='*', type=Path, help='локальные ISO и .app')
    args = parser.parse_args()
    if args.list:
        print('\n'.join(map(describe, devices())) or 'Съёмные USB-диски не найдены.')
        return
    print('USB Installer  /  Ventoy + macOS')
    paths = [p.expanduser().resolve() for p in args.files] or select()
    paths = [p.resolve() for p in paths]
    check(len({p.name.casefold() for p in paths}) == len(paths), 'Повторяются имена образов.')
    apps, isos, mac_sizes = [], [], []
    for p in paths:
        if p.suffix.lower() == '.app':
            apple_tool(p)
            used = sum(f.stat().st_size for f in p.rglob('*') if f.is_file() and not f.is_symlink())
            gib = args.mac_gib if args.mac_gib is not None else max(21, (used + GIB - 1)//GIB + 3)
            check(gib >= 16 and gib * GIB > used + GIB, 'Слишком маленький раздел macOS.')
            mac_sizes.append(gib * GIB)
            apps.append(p)
        else:
            validate_iso(p)
            isos.append(p)
    if args.simulate is not None:
        check(not args.disk and 1 <= args.simulate <= 2048, 'Для симуляции задайте 1–2048 ГиБ без --disk.')
        size = args.simulate * GIB
        print('Виртуальный диск, ГиБ:', args.simulate)
    else:
        drives = devices()
        check(drives, 'Нет доступных съёмных USB-дисков.')
        if args.disk:
            target = next((d for d in drives if d[0]['DeviceIdentifier'] == args.disk), None)
            check(target, 'Диск недоступен или не подходит.')
        else:
            target = drives[menu('Куда записать?', list(map(describe, drives)))]
        print('Выбран', describe(target))
        size = target[0]['TotalSize']
        check(size % 512 == 0, 'Недопустимый размер устройства.')
        for p in paths + [HERE, Path(tempfile.gettempdir())]:
            mount = next((x for x in [p, *p.parents] if x.is_mount()), None)
            for part in target[1]:
                check(not part.get('MountPoint') or Path(part['MountPoint']).resolve() != mount,
                      'Перенесите исходные файлы с целевого диска.')
    for p in isos:
        print('  Ventoy   %6.2f ГиБ  %s' % (p.stat().st_size / GIB, p))
    for app, length in zip(apps, mac_sizes):
        print('  macOS    %6.2f ГиБ  %s' % (length / GIB, app))
    free = capacity(size, sum(p.stat().st_size for p in isos), mac_sizes)
    print('Расчётный запас с учётом служебного места: %.2f ГиБ' % (free / GIB))
    images = []
    for p in isos:
        print('SHA-256  ', p.name, flush=True)
        images.append((p, digest(p)))
        print(' ', images[-1][1])
    if args.check:
        print('План проверен. USB не изменён.')
        return
    with tempfile.TemporaryDirectory(prefix='usb-installer-') as tmp:
        image, sizes = build(Path(tmp), size, mac_sizes)
        print('GPT проверена. Разделы в МиБ:', ', '.join(str(s // MIB) for s in sizes))
        if args.simulate is None:
            install(target, image, sizes, images, apps)


if __name__ == '__main__':
    try:
        main()
    except (KeyboardInterrupt, EOFError):
        sys.exit('\nОперация прервана.')
    except (OSError, ValueError, sp.SubprocessError) as err:
        sys.exit('Ошибка: ' + str(err))
