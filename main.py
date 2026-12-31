"""Interactive multiboot USB builder for macOS."""
import argparse
import curses
import os
import re
import shutil
import subprocess as sp
import sys
import tempfile
from pathlib import Path
from urllib.parse import unquote, urlsplit

from disks import apple_tool, describe, devices, digest, has_mac_image, install, run
from layout import GIB, MIB, capacity, check, finish

HERE = Path(__file__).resolve().parent
DOWNLOADS = Path.home() / 'Downloads'
CACHE = Path.home() / 'Library/Caches/usb-installer'
LIVE = 'ventoy-1.1.19-livecd.iso'
URL = 'https://github.com/ventoy/Ventoy/releases/download/v1.1.19/' + LIVE
SHA = '3ef9d79c62c266f1eaadcd992b7c60fd77f2ec317e47a1fe1ad5359eb8685cc3'


def interactive():
    return sys.stdin.isatty() and sys.stdout.isatty() and os.getenv('TERM', 'dumb') != 'dumb'


def picker(screen, title, rows, cursor=0, selected=None, next_step='', message=''):
    multi = selected is not None
    actions = [('m', 'Download macOS by version'), ('u', 'Download ISO from URL'),
               ('p', 'Add a local file'), ('', 'Continue to ' + next_step)] if multi else []
    files = len(rows)
    rows = rows + [label for _, label in actions]
    typed = ''
    while True:
        height, width = screen.getmaxyx()
        count = max(1, height - 6)
        start = max(0, cursor - count + 1)
        screen.erase()

        def line(y, text, style=0):
            if y < height and width > 1:
                screen.addnstr(y, 0, text, width - 1, style)

        line(0, ' USB Installer   /   ' + title, curses.A_BOLD)
        line(1, '-' * width)
        for i in range(start, min(start + count, len(rows))):
            active = cursor == i
            prefix = f'{i+1:2}  ' if i < files else ' +  '
            label = (' > ' if active else '   ') + prefix + rows[i]
            line(i-start+2, label.ljust(width), curses.A_REVERSE if active else 0)
        if multi:
            line(height-4, f' {selected} selected   |   M macOS   T Tahoe   U ISO URL   P Path   R Remove')
            line(height-3, ' Up/Down Move   Space Toggle   Enter Open / Continue   Q Quit')
        else:
            line(height-3, ' Up/Down Move   Enter Select   Q Quit')
        line(height-2, message or ' Type numbers for direct selection.')
        line(height-1, '> ' + typed)
        key = screen.get_wch()
        # Some terminals send normal cursor sequences even in keypad mode.
        if key == '\x1b':
            screen.timeout(100)
            try:
                if screen.getch() in (ord('['), ord('O')):
                    key = {65: curses.KEY_UP, 66: curses.KEY_DOWN}.get(screen.getch())
            finally:
                screen.timeout(-1)
        if key in ('q', 'Q', '\x04'):
            raise KeyboardInterrupt
        if key in (curses.KEY_UP, curses.KEY_DOWN) and rows:
            cursor = (cursor + (1 if key == curses.KEY_DOWN else -1)) % len(rows)
            typed = ''
        elif key in ('\n', '\r', curses.KEY_ENTER):
            if typed.strip():
                return cursor, typed.strip()
            if not multi:
                return cursor, str(cursor + 1)
            if cursor >= files and actions[cursor-files][0]:
                return cursor, actions[cursor-files][0]
            if selected:
                return cursor, ''
            message = 'Press Space to select an image first.'
        elif key == ' ' and not typed and multi and cursor < files:
            return cursor, 'toggle'
        elif key in (curses.KEY_BACKSPACE, '\b', '\x7f'):
            typed = typed[:-1]
        elif isinstance(key, str):
            if multi and key.lower() in ('p', 'u', 'm', 't', 'r'):
                return cursor, key.lower()
            if key.isdecimal() or (multi and typed and key in (' ', ',')):
                typed += key


def menu(prompt, names):
    if not interactive():
        print('\n' + prompt)
        for i, name in enumerate(names, 1):
            print('  %2d  %s' % (i, name))
    while True:
        if interactive():
            _, answer = curses.wrapper(picker, prompt, names)
        else:
            answer = input('Choose a number or q to quit > ').strip()
        if answer.lower() == 'q':
            raise KeyboardInterrupt
        if answer.isdecimal() and 1 <= int(answer) <= len(names):
            return int(answer) - 1
        print('Enter one of the numbers above.')


def iso_name(url):
    u = urlsplit(url)
    name = unquote(u.path.rsplit('/', 1)[-1])
    check(u.scheme == 'https' and u.hostname and not u.username
          and re.fullmatch(r'[\w][\w .()+-]*\.iso', name, re.I),
          'Enter a direct HTTPS link to an .iso file.')
    return name


def validate_iso(path):
    check(path.is_file() and path.suffix.lower() == '.iso', 'ISO file not found: ' + str(path))
    with path.open('rb') as f:
        f.seek(16 * 2048)
        check(any(f.read(2048)[1:6] in (b'CD001', b'BEA01', b'NSR02', b'NSR03')
                  for _ in range(16)), 'ISO/UDF signature missing: ' + path.name)


def download(url, sha):
    name = iso_name(url)
    check(re.fullmatch('[a-fA-F0-9]{64}', sha), 'SHA-256 must contain 64 hexadecimal characters.')
    folder = CACHE / sha.lower()
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    dest = folder / name
    if not dest.exists():
        with tempfile.TemporaryDirectory(dir=folder) as temp:
            path = Path(temp) / name
            print('Downloading', name, flush=True)
            run('curl', '-q', '--fail', '--location', '--proto', '=https',
                '--proto-redir', '=https', '--retry', '2', '--progress-bar',
                '--output', str(path), url)
            check(digest(path) == sha.lower(), 'SHA-256 mismatch. Download discarded.')
            validate_iso(path)
            path.replace(dest)
    else:
        check(digest(dest) == sha.lower(), 'Invalid cached file: ' + str(dest))
    return dest


RECENT_MACOS = [('27', 'Golden Gate'), ('26', 'Tahoe'), ('15', 'Sequoia'),
                ('14', 'Sonoma'), ('13', 'Ventura')]


def fetch_mac(tahoe=False, *, latest=None):
    print('Checking available macOS versions with Apple...', flush=True)
    try:
        listing = sp.check_output(['softwareupdate', '--list-full-installers'], text=True, timeout=90)
    except sp.TimeoutExpired:
        raise ValueError('Apple catalog timed out. Retry or add a full installer to macos/.')
    rows = re.findall(r'Title: (.*?), Version: ([0-9.]+),', listing)
    check(rows, 'Apple returned no available installers.')
    family = 'Tahoe' if tahoe else None
    major = '26'
    if latest:
        major, family = latest
    elif not tahoe:
        labels = []
        for number, name in RECENT_MACOS:
            available = sum(v.startswith(number + '.') for _, v in rows)
            status = f'{available} available' if available else 'Local installer required'
            labels.append(f'macOS {number:2}  {name:16} {status}')
        index = menu('macOS downloads', labels + ['All versions offered by Apple', 'Back to images'])
        if index == len(labels) + 1:
            return None
        if index < len(labels):
            major, family = RECENT_MACOS[index]
    if family:
        rows = [(a, b) for a, b in rows if b.startswith(major + '.')]
        check(rows, f'{family}: put the full .app in macos/ or use P to add it.')
    if latest:
        title, version = max(rows, key=lambda row: tuple(map(int, row[1].split('.'))))
    else:
        title, version = rows[menu('Available macOS installers', [a + '  ' + b for a, b in rows])]
    print(f'Downloading {title} {version} to Applications...', flush=True)
    run('softwareupdate', '--fetch-full-installer', '--full-installer-version', version)
    apps = sorted(Path('/Applications').glob('Install macOS*.app'))
    if family:
        apps = [p for p in apps if family.lower() in p.name.lower()]
    if latest:
        app = Path('/Applications') / f'Install {title}.app'
        if app not in apps:
            matches = [p for p in apps if has_mac_image(p)]
            check(len(matches) == 1, f'No unique full installer found for {title} after download.')
            app = matches[0]
        apple_tool(app)
        return app
    check(apps, 'Select the downloaded .app by path instead.')
    return apps[menu('Choose the downloaded installer for ' + title, [p.name for p in apps])]


def local_images():
    paths = []
    for folder in (HERE / 'iso', DOWNLOADS):
        paths.extend(sorted(p for p in folder.glob('*') if p.is_file()
                            and p.suffix.lower() == '.iso' and p.name != LIVE))
    paths.extend(sorted(p for p in (HERE / 'macos').glob('*.app') if p.is_dir()))
    paths.extend(sorted(Path('/Applications').glob('Install macOS*.app')))
    return paths


def select(next_step='choose a USB drive'):
    paths = list(dict.fromkeys(p.resolve() for p in local_images()))
    for release in RECENT_MACOS[:3]:
        apps = [p for p in paths if isinstance(p, Path) and p.suffix.lower() == '.app'
                and release[1].lower() in p.name.lower()]
        for app in apps:
            if not has_mac_image(app):
                paths.remove(app)
        if not any(app in paths for app in apps):
            paths.append(release)
    selected = []
    cursor = 0
    message = ''
    title = 'Step 1 of 3  /  Choose images'
    def image_rows():
        rows = []
        for path in paths:
            mark = '[x]' if path in selected else '[ ]'
            if isinstance(path, tuple):
                rows.append(f'{mark}     Download   macOS {path[0]} {path[1]}')
                continue
            size = ('macOS' if path.suffix.lower() == '.app'
                    else f'{path.stat().st_size / GIB:.2f} GiB')
            label = path.relative_to(HERE) if HERE in path.parents else path.name
            rows.append(f'{mark}    {size:>9}   {label}')
        return rows

    def choose_images(screen):
        position = cursor
        notice = message
        while True:
            position, choice = picker(screen, title, image_rows(), position, len(selected), next_step, notice)
            if choice != 'toggle':
                return position, choice
            notice = ''
            item = paths[position]
            if item in selected:
                selected.remove(item)
            else:
                selected.append(item)

    while True:
        if interactive():
            cursor, action = curses.wrapper(choose_images)
            message = ''
        else:
            print('\n' + title)
            for i, row in enumerate(image_rows(), 1):
                print(f' {i:2}  {row}')
            print('P Add by path   U Download ISO   M Download macOS   T Download Tahoe')
            print('R Remove by number   Q Quit')
            print(f'{len(selected)} selected. Type numbers separated by spaces to add images.')
            if selected:
                print(f'Press Enter to {next_step}.')
            action = input('> ').strip()
        if action.lower() == 'q':
            raise KeyboardInterrupt
        try:
            if not action and selected:
                for i, item in enumerate(selected):
                    if isinstance(item, tuple):
                        app = fetch_mac(latest=item).resolve()
                        paths[paths.index(item)] = app
                        selected[i] = app
                return selected
            if action.lower() == 'p':
                path = Path(input('Full path to .iso or .app > ').strip().strip('"').strip("'")).expanduser()
                check(path.is_absolute() and path.exists(), 'Enter a valid absolute path.')
            elif action.lower() == 'u':
                url = input('Direct HTTPS link to ISO > ').strip()
                iso_name(url)
                path = download(url, input('Publisher SHA-256 > ').strip())
            elif action.lower() in ('m', 't'):
                path = fetch_mac(tahoe=action.lower() == 't')
                if path is None:
                    continue
            else:
                remove = action.lower() == 'r'
                if remove:
                    action = input('Image numbers to remove > ').strip()
                nums = action.replace(',', ' ').split()
                check(nums and all(x.isdecimal() and 1 <= int(x) <= len(paths) for x in nums),
                      'Enter valid image numbers or a letter from the menu.')
                for x in nums:
                    item = paths[int(x)-1]
                    if remove and item in selected:
                        selected.remove(item)
                    elif not remove and item not in selected:
                        selected.append(item)
                continue
            path = path.resolve()
            check(path.suffix.lower() in ('.iso', '.app'), 'Choose an ISO or macOS app.')
            if path not in paths:
                paths.append(path)
            cursor = paths.index(path)
            if path not in selected:
                selected.append(path)
        except (ValueError, OSError, sp.CalledProcessError) as err:
            message = 'Selection error: ' + str(err)
            if not interactive():
                print(message)


def build(folder, size, mac_sizes):
    check(shutil.which('qemu-system-x86_64'), 'qemu-system-x86_64 was not found. See README.md.')
    live = DOWNLOADS / LIVE
    if not live.is_file():
        live = download(URL, SHA)
    else:
        check(digest(live) == SHA, 'Ventoy LiveCD SHA-256 mismatch.')
    path = folder / 'stick.raw'
    with path.open('xb') as f:
        f.truncate(size)
    print('Preparing Ventoy on a temporary disk in QEMU...', flush=True)
    run('/bin/sh', str(HERE / 'ventoy.sh'), str(live), str(size // 512),
        str(sum(mac_sizes)), cwd=folder, timeout=180)
    with (folder / 'status.raw').open('rb') as f:
        check(f.read(3) == b'OK\n', 'Ventoy did not confirm installation in QEMU.')
    return path, finish(path, mac_sizes)


def main():
    parser = argparse.ArgumentParser(prog='usb-installer.sh', description='USB Installer • macOS / Ventoy')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--list', action='store_true', help='list removable USB drives')
    mode.add_argument('--check', action='store_true', help='check the plan without writing to USB')
    mode.add_argument('--simulate', type=int, metavar='GiB',
                      help='build a temporary partition layout without USB')
    parser.add_argument('--disk', help='drive ID from --list, e.g. disk5')
    parser.add_argument('--mac-gib', type=int, help='partition size per macOS installer in GiB')
    parser.add_argument('files', nargs='*', type=Path, help='local ISO files and macOS installer apps')
    args = parser.parse_args()
    if args.list:
        print('\n'.join(map(describe, devices())) or 'No removable USB drives found.')
        return
    print('USB Installer  /  Ventoy + macOS')
    if args.check:
        print('CHECK ONLY  /  No USB writes')
    elif args.simulate is not None:
        print('SIMULATION  /  Temporary disk only')
    next_step = 'review the plan' if args.disk or args.simulate is not None else 'choose a USB drive'
    if not args.files:
        print('Local folders: iso/ and macos/  |  Also scanning Downloads and Applications')
    paths = [p.expanduser().resolve() for p in args.files] or select(next_step)
    paths = [p.resolve() for p in paths]
    check(len({p.name.casefold() for p in paths}) == len(paths), 'Duplicate image names. Choose files with distinct names.')
    apps, isos, mac_sizes = [], [], []
    for p in paths:
        if p.suffix.lower() == '.app':
            apple_tool(p)
            used = sum(f.stat().st_size for f in p.rglob('*') if f.is_file() and not f.is_symlink())
            gib = args.mac_gib if args.mac_gib is not None else max(21, (used + GIB - 1)//GIB + 3)
            check(gib >= 16 and gib * GIB > used + GIB, 'The macOS partition is too small.')
            mac_sizes.append(gib * GIB)
            apps.append(p)
        else:
            validate_iso(p)
            isos.append(p)
    if args.simulate is not None:
        check(not args.disk and 1 <= args.simulate <= 2048, 'Use 1–2048 GiB for simulation and omit --disk.')
        size = args.simulate * GIB
        print('Step 2 of 3  /  Virtual drive size in GiB:', args.simulate)
    else:
        drives = devices()
        check(drives, 'No compatible removable USB drives found.')
        if args.disk:
            target = next((d for d in drives if d[0]['DeviceIdentifier'] == args.disk), None)
            check(target, 'Drive unavailable or unsupported.')
        else:
            target = drives[menu('Step 2 of 3  /  Choose a USB drive', list(map(describe, drives)))]
        if args.disk:
            print('Step 2 of 3  /  USB drive')
        print('Target:', describe(target))
        size = target[0]['TotalSize']
        check(size % 512 == 0, 'Invalid device size.')
        for p in paths + [HERE, Path(tempfile.gettempdir())]:
            mount = next((x for x in [p, *p.parents] if x.is_mount()), None)
            for part in target[1]:
                check(not part.get('MountPoint') or Path(part['MountPoint']).resolve() != mount,
                      'Move the source files off the target drive.')
    print('\nStep 3 of 3  /  Review the plan')
    for p in isos:
        print('  Ventoy   %6.2f GiB  %s' % (p.stat().st_size / GIB, p.name))
    for app, length in zip(apps, mac_sizes):
        print('  macOS    %6.2f GiB  %s' % (length / GIB, app.name))
    free = capacity(size, sum(p.stat().st_size for p in isos), mac_sizes)
    print('Estimated free space after overhead: %.2f GiB' % (free / GIB))
    images = []
    for p in isos:
        print('SHA-256  ', p.name, flush=True)
        images.append((p, digest(p, 'Hashing')))
        print(' ', images[-1][1])
    if args.check:
        print('Check complete. No changes were made to the USB drive.')
        print('To create the USB, run the same command without --check and confirm the drive.')
        return
    with tempfile.TemporaryDirectory(prefix='usb-installer-') as tmp:
        image, sizes = build(Path(tmp), size, mac_sizes)
        print('GPT verified. Partition sizes in MiB:', ', '.join(str(s // MIB) for s in sizes))
        if args.simulate is None:
            install(target, image, sizes, images, apps)


if __name__ == '__main__':
    try:
        main()
    except (KeyboardInterrupt, EOFError):
        sys.exit('\nCancelled.')
    except (OSError, ValueError, sp.SubprocessError) as err:
        sys.exit('Error: ' + str(err))
