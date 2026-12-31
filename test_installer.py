import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import disks
import main
from layout import GIB, MIB, capacity, finish, ranges, read_table


def usb():
    return dict(DeviceIdentifier='disk7', Internal=False, WholeDisk=True, Removable=True,
                Writable=True, BusProtocol='USB', DeviceBlockSize=512, DeviceTreePath='port1',
                VirtualOrPhysical='Physical', MediaName='Test USB', TotalSize=64*GIB)


class Safety(unittest.TestCase):
    def test_filter(self):
        self.assertTrue(disks.eligible(usb()))
        for key, value in dict(Internal=True, WholeDisk=False, Removable=False, Writable=False,
                               DeviceBlockSize=4096, BusProtocol='PCI', VirtualOrPhysical='Virtual',
                               DeviceIdentifier='disk7s1').items():
            self.assertFalse(disks.eligible(dict(usb(), **{key: value})))

    def test_swap(self):
        with patch('disks.devices', return_value=[(dict(usb(), DeviceTreePath='port2'), [])]):
            with self.assertRaises(ValueError):
                disks.guard((usb(), []))

    def test_layout_change(self):
        with patch('disks.devices', return_value=[(usb(), [{'Size': 123}])]):
            with self.assertRaises(ValueError):
                disks.guard((usb(), []), True)

    def test_cancel_before_sudo(self):
        with patch('disks.devices', return_value=[(usb(), [])]), patch('disks.ranges'), \
             patch('builtins.input', side_effect=['ERASE disk8', 'no']), patch('disks.run') as run:
            disks.install((usb(), []), None, [], [], [])
            run.assert_not_called()

    def test_empty_confirmation_retries_until_quit(self):
        with patch('disks.devices', return_value=[(usb(), [])]), patch('disks.ranges'), \
             patch('builtins.input', side_effect=['', 'q']), patch('disks.run') as run:
            disks.install((usb(), []), None, [], [], [])
            run.assert_not_called()

    def test_exact_confirmation_reaches_sudo(self):
        with patch('disks.devices', return_value=[(usb(), [])]), patch('disks.ranges'), \
             patch('builtins.input', side_effect=['', 'yes']), \
             patch('disks.run', side_effect=PermissionError) as run:
            with self.assertRaises(PermissionError):
                disks.install((usb(), []), None, [], [], [])
            run.assert_called_once_with('sudo', '-v')

    def test_capacity(self):
        self.assertGreater(capacity(61504880640, 14900295168, [21*GIB]*2), 0)
        with self.assertRaises(ValueError):
            capacity(61504880640, 22746732032, [21*GIB]*2)

    def test_https(self):
        self.assertEqual(main.iso_name('https://example.org/a.iso?x=3'), 'a.iso')
        for u in ['http://example.org/a.iso', 'file:///a.iso', 'https://x/a%2Fb.iso',
                  'https://x/page', 'https://x/%00.iso']:
            with self.assertRaises(ValueError):
                main.iso_name(u)

    def test_download(self):
        with tempfile.TemporaryDirectory() as tmp, patch('main.CACHE', Path(tmp)):
            data = bytearray(40000)
            data[32769:32774] = b'CD001'
            def fake(*args):
                Path(args[-2]).write_bytes(data)
            with patch('main.run', side_effect=fake) as run:
                sha = disks.hashlib.sha256(data).hexdigest()
                url = 'https://example.org/os.iso'
                self.assertEqual(main.download(url, sha).read_bytes(), data)
                main.download(url, sha)
                self.assertEqual(run.call_count, 1)
                with self.assertRaises(ValueError):
                    main.download(url, '0'*64)

    def test_bad_image(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp)/'error.iso'
            p.write_text('<html>404</html>')
            with self.assertRaises(ValueError):
                main.validate_iso(p)
            with self.assertRaises(ValueError):
                finish(p, [])

    @unittest.skipUnless(os.getenv('USB_QEMU_TEST'), 'set USB_QEMU_TEST=1 for QEMU')
    def test_qemu(self):
        with tempfile.TemporaryDirectory() as tmp:
            path, sizes = main.build(Path(tmp), 61504880640, [21*GIB]*2)
            self.assertEqual(sizes[1:], [32*MIB, 21*GIB-2*MIB, 21*GIB-2*MIB])
            self.assertLess(sum(b-a for a,b in ranges(path)), 128*MIB)
            with path.open('r+b') as f:
                self.assertEqual(read_table(f, 1)[2], read_table(f, 120126719)[2])
                f.seek(512 + 56)
                f.write(bytes(16))
                with self.assertRaises(ValueError):
                    read_table(f, 1)


class ImageSelection(unittest.TestCase):
    def choose(self, answers):
        import contextlib
        import io
        output = io.StringIO()
        with tempfile.TemporaryDirectory() as tmp:
            files = [Path(tmp) / (str(i) + '.iso') for i in range(1, 7)]
            for path in files:
                path.touch()
            with patch('main.local_images', return_value=files), \
                 patch('builtins.input', side_effect=answers), contextlib.redirect_stdout(output):
                selected = main.select()
        return [p.name for p in selected], output.getvalue()

    def test_enter_continues_after_selection(self):
        names, output = self.choose(['1 2 5 6', ''])
        self.assertEqual(names, ['1.iso', '2.iso', '5.iso', '6.iso'])
        self.assertEqual(output.count('[x]'), 4)
        self.assertIn('Press Enter to choose a USB drive', output)

    def test_add_remove_and_retry(self):
        names, _ = self.choose(['', '10', '1 2', '1', 'r', '2', ''])
        self.assertEqual(names, ['1.iso'])

    def test_download_selected_only(self):
        with patch('main.fetch_mac', return_value=Path('/Applications/Install macOS Tahoe.app')) as fetch:
            names, output = self.choose(['7 8', 'r', '7', ''])
        self.assertEqual(names, ['Install macOS Tahoe.app'])
        fetch.assert_called_once_with(latest=('26', 'Tahoe'))
        for label in ('27 Golden Gate', '26 Tahoe', '15 Sequoia'):
            self.assertIn(label, output)

    def test_incomplete_app_becomes_download(self):
        app = Path('/Applications/Install macOS 27 Golden Gate.app')
        with patch('main.local_images', return_value=[app]), patch('main.has_mac_image', return_value=False), \
             patch('main.fetch_mac', return_value=app) as fetch, patch('builtins.input', side_effect=['1', '']):
            self.assertEqual(main.select(), [app])
            fetch.assert_called_once_with(latest=('27', 'Golden Gate'))

    def test_quit(self):
        with self.assertRaises(KeyboardInterrupt):
            self.choose(['q'])

    def test_project_folders(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name in ('iso', 'macos', 'Downloads'):
                (root / name).mkdir()
            iso = root / 'iso/Linux.ISO'
            app = root / 'macos/Install macOS Test.app'
            legacy = root / 'Downloads/Other.iso'
            iso.touch()
            app.mkdir()
            legacy.touch()
            (root / 'iso'/main.LIVE).touch()
            with patch('main.HERE', root), patch('main.DOWNLOADS', legacy.parent):
                files = main.local_images()
            self.assertEqual(files[:3], [iso, legacy, app])
            self.assertNotIn(root / 'iso'/main.LIVE, files)


class TerminalPicker(unittest.TestCase):
    def test_move_and_toggle(self):
        from unittest.mock import Mock
        screen = Mock()
        screen.getmaxyx.return_value = (24, 80)
        screen.get_wch.side_effect = [main.curses.KEY_DOWN, ' ']
        self.assertEqual(main.picker(screen, 'Images', ['A', 'B'], selected=0), (1, 'toggle'))
        screen.get_wch.side_effect = [main.curses.KEY_UP, '\n']
        self.assertEqual(main.picker(screen, 'USB', ['A', 'B']), (1, '2'))

    def test_latest_mac(self):
        listing = 'Title: macOS Tahoe, Version: 26.9,\nTitle: macOS Tahoe, Version: 26.10,'
        app = Path('/Applications/Install macOS Tahoe.app')
        with patch('main.sp.check_output', return_value=listing), patch('main.run') as run, \
             patch('main.apple_tool') as verify, patch.object(Path, 'glob', return_value=[app]):
            self.assertEqual(main.fetch_mac(latest=('26', 'Tahoe')), app)
            run.assert_called_once_with('softwareupdate', '--fetch-full-installer',
                                        '--full-installer-version', '26.10')
            verify.assert_called_once_with(app)

    def test_tahoe_only(self):
        listing = 'Title: macOS Golden Gate, Version: 27.3.1,\nTitle: macOS Tahoe, Version: 26.5,'
        app = Path('/Applications/Install macOS Tahoe.app')
        with patch('main.sp.check_output', return_value=listing), patch('main.run') as run, \
             patch('main.menu', return_value=0), patch.object(Path, 'glob', return_value=[
                 Path('/Applications/Install macOS Golden Gate.app'), app]):
            self.assertEqual(main.fetch_mac(tahoe=True), app)
            run.assert_called_once_with('softwareupdate', '--fetch-full-installer',
                                        '--full-installer-version', '26.5')

    def test_mac_family_and_all_versions(self):
        listing = 'Title: macOS Sequoia, Version: 15.8.5,\nTitle: macOS Ventura, Version: 13.7,'
        app = Path('/Applications/Install macOS Sequoia.app')
        with patch('main.sp.check_output', return_value=listing), patch('main.run') as run, \
             patch('main.menu', side_effect=[2, 0, 0, 5, 0, 0, 3, 6]) as menu, \
             patch.object(Path, 'glob', return_value=[app]):
            self.assertEqual(main.fetch_mac(), app)
            self.assertEqual(menu.call_args_list[1][0][1], ['macOS Sequoia  15.8.5'])
            self.assertEqual(main.fetch_mac(), app)
            self.assertEqual(len(menu.call_args_list[4][0][1]), 2)
            with self.assertRaisesRegex(ValueError, 'Sonoma'):
                main.fetch_mac()
            self.assertIsNone(main.fetch_mac())
            self.assertEqual(run.call_count, 2)

    def test_arrow_to_download_action(self):
        from unittest.mock import Mock
        screen = Mock()
        screen.getmaxyx.return_value = (24, 80)
        screen.get_wch.side_effect = [main.curses.KEY_DOWN, '\n']
        self.assertEqual(main.picker(screen, 'Images', ['A'], selected=0), (1, 'm'))


class RawWriter(unittest.TestCase):
    def test_one_open_for_all_extents(self):
        import subprocess
        launch = subprocess.Popen
        end = 61504880640
        offset = 76020928 * 512
        spans = [(end - 65536, end), (offset, offset + 8*MIB + 512), (0, 512)]
        with tempfile.TemporaryDirectory() as tmp:
            image, dest = Path(tmp)/'image', Path(tmp)/'device'
            with image.open('wb') as src, dest.open('wb') as out:
                out.truncate(end)
                out.seek(512)
                out.write(b'untouched')
                for i, (start, stop) in enumerate(spans):
                    src.seek(start)
                    src.write(bytes([i+1]) * (stop-start))

            def local_writer(command, **kwargs):
                self.assertEqual(command[-1], '/dev/rdisk7')
                return launch([*command[2:-1], str(dest)], **kwargs)

            with patch('disks.guard') as guard, patch('disks.sp.Popen', side_effect=local_writer) as opened:
                disks.write_extents((usb(), []), image, spans)
                opened.assert_called_once()
                self.assertEqual(guard.call_count, 1 + len(spans))
            with dest.open('rb') as out:
                for i, (start, stop) in enumerate(spans):
                    out.seek(start)
                    self.assertEqual(out.read(stop-start), bytes([i+1]) * (stop-start))
                out.seek(512)
                self.assertEqual(out.read(9), b'untouched')

    def test_unmount_before_write_and_remount_after_error(self):
        events = []

        def fail_write(*args):
            events.append(('write',))
            raise OSError(16, 'Resource busy')

        with patch('disks.guard'), patch('disks.ranges'), patch('builtins.input', return_value='yes'), \
             patch('disks.run', side_effect=lambda *args: events.append(args)), \
             patch('disks.write_extents', side_effect=fail_write):
            with self.assertRaisesRegex(OSError, 'Resource busy'):
                disks.install((usb(), []), None, [], [], [])
        self.assertEqual(events, [('sudo', '-v'), ('diskutil', 'unmountDisk', 'disk7'),
                                  ('write',), ('diskutil', 'mountDisk', 'disk7')])


class Display(unittest.TestCase):
    def test_toggles_share_one_screen(self):
        from unittest.mock import Mock
        screen = Mock()
        screen.getmaxyx.return_value = (24, 80)
        screen.get_wch.side_effect = [' ', ' ', ' ', '\n']
        path = Path(__file__).resolve()
        with patch('main.interactive', return_value=True), patch('main.local_images', return_value=[path]), \
             patch('main.curses.wrapper', side_effect=lambda fn: fn(screen)) as wrapper:
            self.assertEqual(main.select(), [path])
            wrapper.assert_called_once()

    def test_transfer_and_verification_progress(self):
        import io
        output = io.StringIO()
        data = b'x' * (4 * MIB + 1)
        with tempfile.TemporaryDirectory() as tmp, patch('sys.stdout', output):
            path = Path(tmp)/'image.iso'
            path.write_bytes(data)
            copied = io.BytesIO()
            with patch('disks.time.monotonic', side_effect=[0, 1, 2]):
                disks.transfer(path, copied.write, 'Copying')
            self.assertEqual(copied.getvalue(), data)
            self.assertEqual(disks.digest(path, 'Verifying'), disks.hashlib.sha256(data).hexdigest())
        self.assertIn('Copying  99%', output.getvalue())
        self.assertIn('Verifying 100%', output.getvalue())
        self.assertIn('MiB/s  ETA', output.getvalue())


class InstallerPayload(unittest.TestCase):
    def test_incomplete_app_stops_before_drive_selection(self):
        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp) / 'Install macOS Test.app'
            tool = app / 'Contents/Resources/createinstallmedia'
            tool.parent.mkdir(parents=True)
            tool.touch()
            support = app / 'Contents/SharedSupport'
            support.mkdir()
            with patch('main.sys.argv', ['main.py', str(app)]), patch('main.devices') as devices, \
                 patch('main.build') as build, patch('main.install') as install:
                with self.assertRaisesRegex(ValueError, 'Incomplete macOS installer'):
                    main.main()
                devices.assert_not_called()
                build.assert_not_called()
                install.assert_not_called()
            for name in ('SharedSupport.dmg', 'InstallESD.dmg'):
                image = support / name
                image.touch()
                with self.assertRaisesRegex(ValueError, 'Incomplete macOS installer'):
                    disks.apple_tool(app)
                image.write_bytes(b'payload')
                with patch('disks.run') as run:
                    self.assertEqual(disks.apple_tool(app), str(tool))
                    run.assert_called_once_with('codesign', '--verify', '-R=anchor apple', str(tool))
                image.unlink()
