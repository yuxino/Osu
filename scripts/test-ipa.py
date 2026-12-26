"""Offline packaging tests with synthetic Mach-O headers, no device or signing required."""
import contextlib
import io
from pathlib import Path
import plistlib
import struct
import tempfile
import unittest

import ipa


def executable(platform=2, signed=False):
    commands = struct.pack('<6I', 0x32, 24, platform, 0, 0, 0)
    if signed:
        commands += struct.pack('<4I', 0x1d, 16, 0, 0)
    return struct.pack('<8I', 0xfeedfacf, 0x0100000c, 0, 2, 1 + signed, len(commands), 0, 0) + commands


class PackagingTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.app = Path(temp.name) / 'osu.app'
        self.output = Path(temp.name) / 'Osu.ipa'
        self.broadcast = self.app / 'PlugIns/MimiBroadcast.appex'
        for name in ['osu', *ipa.EXTENSIONS]:
            folder = self.app if name == 'osu' else self.app / f'PlugIns/{name}.appex'
            folder.mkdir(parents=True)
            info = dict(CFBundleExecutable=name, CFBundleSupportedPlatforms=['iPhoneOS'],
                        CFBundleDisplayName='Osu', CFBundleIdentifier='org.example.osu',
                        CFBundleShortVersionString='1.0.0', CFBundleVersion='1')
            if name != 'osu':
                info['CFBundleIdentifier'] += '.' + name
                info['NSExtension'] = {'NSExtensionPointIdentifier': ipa.EXTENSIONS[name]}
            if name == 'MimiBroadcast':
                info['CFBundleDisplayName'] = 'Osu Audio'
                info['NSExtension']['RPBroadcastProcessMode'] = 'RPBroadcastProcessModeSampleBuffer'
            (folder / 'Info.plist').write_bytes(plistlib.dumps(info))
            (folder / name).write_bytes(executable())
            (folder / name).chmod(0o755)
        (self.app / 'main.jsbundle').write_bytes(b'fixture')

    def test_rejects_invalid_replacements(self):
        with contextlib.redirect_stdout(io.StringIO()):
            ipa.package(self.app, self.output)
            ipa.verify(self.output)
        original = self.output.read_bytes()
        cases = [
            (self.app / 'osu', executable(platform=7), 'device binary'),
            (self.broadcast / 'MimiBroadcast', executable(signed=True), 'signature'),
            (self.broadcast / 'embedded.mobileprovision', b'profile', 'signing'),
            (self.app / 'main.jsbundle', b'', 'JavaScript'),
            (self.app / 'main.jsbundle', bytes(ipa.ROOT), 'project path'),
        ]
        for file, data, error in cases:
            with self.subTest(error=error):
                previous = file.read_bytes() if file.exists() else None
                file.write_bytes(data)
                with self.assertRaisesRegex(ValueError, error):
                    ipa.package(self.app, self.output)
                self.assertEqual(self.output.read_bytes(), original)
                if previous is None:
                    file.unlink()
                else:
                    file.write_bytes(previous)

    def test_requires_matching_broadcast_extension(self):
        plist = self.broadcast / 'Info.plist'
        info = plistlib.loads(plist.read_bytes())
        info['CFBundleIdentifier'] = 'org.another.app.MimiBroadcast'
        plist.write_bytes(plistlib.dumps(info))
        with self.assertRaisesRegex(ValueError, 'Mismatched extension'):
            ipa.package(self.app, self.output)
        self.broadcast.rename(self.broadcast.with_suffix('.disabled'))
        with self.assertRaisesRegex(ValueError, 'Osu Audio'):
            ipa.package(self.app, self.output)


if __name__ == '__main__':
    unittest.main()
