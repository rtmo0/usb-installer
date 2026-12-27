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


def fetch_mac():
    print('Checking available macOS versions with Apple...', flush=True)
    listing = sp.check_output(['softwareupdate', '--list-full-installers'], text=True)
    rows = re.findall(r'Title: (.*?), Version: ([0-9.]+),', listing)
    check(rows, 'Apple returned no available installers.')
    title, version = rows[menu('Available macOS installers', [a + '  ' + b for a, b in rows])]
    print(f'Downloading {title} {version} to Applications...', flush=True)
    run('softwareupdate', '--fetch-full-installer', '--full-installer-version', version)
    apps = sorted(Path('/Applications').glob('Install macOS*.app'))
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
    selected = []
    while True:
        print('\nStep 1 of 3  /  Choose images')
        print('  #    Selected    Size     Image')
        for i, path in enumerate(paths, 1):
            size = ('macOS' if path.suffix.lower() == '.app'
                    else f'{path.stat().st_size / GIB:.2f} GiB')
            mark = '[x]' if path in selected else '[ ]'
            label = path.relative_to(HERE) if HERE in path.parents else path.name
            print(f' {i:2}      {mark}    {size:>9}   {label}')
        if not paths:
            print('  Put ISOs in iso/ or installer apps in macos/, or add one below.')
        print('\n  P  Add by path     U  Download ISO     M  Download macOS')
        print('  R  Remove by number                     Q  Quit')
        print(f'\n  {len(selected)} selected. Type numbers separated by spaces to add images.')
        if selected:
            print(f'  Press Enter to {next_step}.')
        action = input('> ').strip()
        if action.lower() == 'q':
            raise KeyboardInterrupt
        if not action and selected:
            return selected
        try:
            if action.lower() == 'p':
                path = Path(input('Full path to .iso or .app > ').strip().strip('"').strip("'")).expanduser()
                check(path.is_absolute() and path.exists(), 'Enter a valid absolute path.')
            elif action.lower() == 'u':
                url = input('Direct HTTPS link to ISO > ').strip()
                iso_name(url)
                path = download(url, input('Publisher SHA-256 > ').strip())
            elif action.lower() == 'm':
                path = fetch_mac()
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
            if path not in selected:
                selected.append(path)
        except (ValueError, OSError, sp.CalledProcessError) as err:
            print('Selection error:', err)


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
        images.append((p, digest(p)))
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
