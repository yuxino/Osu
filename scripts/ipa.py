"""Build an unsigned Osu IPA for local signing, or inspect one without installing it."""
import argparse
import hashlib
import os
from pathlib import Path, PurePosixPath
import plistlib
import stat
import struct
import subprocess
import tempfile
from zipfile import BadZipFile, ZipFile, ZIP_DEFLATED

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / '.build/ipa'
HOST = 'Payload/osu.app'
MACHO = b'\xcf\xfa\xed\xfe'
EXTENSIONS = {
    'MimiBroadcast': 'com.apple.broadcast-services-upload',
    'OsuSubtitles': 'com.apple.widgetkit-extension',
}


def build():
    workspace = ROOT / 'ios/osu.xcworkspace'
    if not workspace.is_dir():
        raise ValueError('Run ios:prebuild, ios:configure and pod install first (see CONTRIBUTING.md).')
    derived = BUILD / 'DerivedData'
    env = {k: v for k, v in os.environ.items() if not k.startswith('EXPO_PUBLIC_')}
    # Local Objective-C/C++ dependencies include __FILE__ in diagnostics.
    flags = f'$(inherited) "-ffile-prefix-map={ROOT}=."'
    subprocess.run([
        'xcodebuild', '-workspace', str(workspace), '-scheme', 'osu',
        '-configuration', 'Release', '-destination', 'generic/platform=iOS',
        '-jobs', '4', f'OTHER_CFLAGS={flags}', f'OTHER_CPLUSPLUSFLAGS={flags}',
        '-derivedDataPath', str(derived), 'CODE_SIGNING_ALLOWED=NO',
        'CODE_SIGNING_REQUIRED=NO', f'HERMES_CLI_PATH={ROOT}/scripts/ipa-hermes.sh', 'build',
    ], cwd=ROOT, check=True, env={**env, 'EXPO_NO_DOTENV': '1', 'NODE_ENV': 'production'})
    return derived / 'Build/Products/Release-iphoneos/osu.app'


def check_binary(name, data):
    # arm64 alone also matches Apple Silicon simulators. Check the Mach-O platform.
    magic, cpu, _, _, count, size = struct.unpack_from('<6I', data)
    if magic != 0xfeedfacf or cpu != 0x0100000c or 32 + size > len(data):
        raise ValueError(f'Expected a thin arm64 executable in {name}')
    offset = 32
    device = False
    for _ in range(count):
        command, length = struct.unpack_from('<2I', data, offset)
        if length < 8 or offset + length > 32 + size:
            raise ValueError(f'Invalid Mach-O command in {name}')
        if command == 0x1d:  # LC_CODE_SIGNATURE
            raise ValueError(f'Unexpected signature in {name}')
        if command == 0x32:  # LC_BUILD_VERSION / PLATFORM_IOS
            device = length >= 24 and struct.unpack_from('<I', data, offset + 8)[0] == 2
        offset += length
    if offset != 32 + size or not device:
        raise ValueError(f'Expected an iOS device binary in {name}')


def verify(path):
    with ZipFile(path) as archive:
        names = set()
        binaries = set()
        for entry in archive.infolist():
            name = entry.filename
            parts = PurePosixPath(name).parts
            if (not name.startswith(HOST + '/') or name in names or '..' in parts or
                    '\\' in name or stat.S_ISLNK(entry.external_attr >> 16)):
                raise ValueError(f'Unexpected ZIP entry: {name}')
            names.add(name)
            if ('_CodeSignature' in parts or name.lower().endswith(('.mobileprovision', '.p8', '.p12',
                    '.pem', '.key', '.cer', '.map', '.swift', '.entitlements', '.env', '.env.local'))):
                raise ValueError(f'Unexpected signing or development file: {name}')
            data = archive.read(entry)  # Also verifies CRC for every file.
            if os.fsencode(ROOT) in data:
                raise ValueError(f'Local project path embedded in {name}')
            if data.startswith(MACHO):
                check_binary(name, data)
                binaries.add(name)

        def bundle(folder):
            info = plistlib.loads(archive.read(f'{folder}/Info.plist'))
            binary = f"{folder}/{info['CFBundleExecutable']}"
            if binary not in binaries:
                raise ValueError(f'Expected Mach-O executable in {folder}')
            mode = archive.getinfo(binary).external_attr >> 16
            if info['CFBundleSupportedPlatforms'] != ['iPhoneOS'] or not mode & 0o111:
                raise ValueError(f'Expected an executable iPhoneOS bundle in {folder}')
            return info

        host = bundle(HOST)
        if host['CFBundleDisplayName'] != 'Osu' or not archive.getinfo(f'{HOST}/main.jsbundle').file_size:
            raise ValueError('Expected Osu with an embedded JavaScript bundle')
        plugins = {part for name in names for part in name.split('/') if part.endswith('.appex')}
        if plugins != {f'{name}.appex' for name in EXTENSIONS}:
            raise ValueError('Expected only the Osu Audio and OsuSubtitles extensions')
        for target, point in EXTENSIONS.items():
            extension = bundle(f'{HOST}/PlugIns/{target}.appex')
            if (extension['NSExtension']['NSExtensionPointIdentifier'] != point or
                    extension['CFBundleIdentifier'] != f"{host['CFBundleIdentifier']}.{target}" or
                    any(extension[k] != host[k] for k in ['CFBundleVersion', 'CFBundleShortVersionString'])):
                raise ValueError(f'Mismatched extension: {target}')
            if target == 'MimiBroadcast' and (extension['CFBundleDisplayName'] != 'Osu Audio' or
                    extension['NSExtension']['RPBroadcastProcessMode'] != 'RPBroadcastProcessModeSampleBuffer'):
                raise ValueError('Expected the Osu Audio sample buffer extension')
        print(f"Unsigned Osu {host['CFBundleShortVersionString']} ({host['CFBundleVersion']}), "
              f"iPhoneOS arm64, JavaScript and both extensions checked.")
    print('SHA-256:', hashlib.sha256(path.read_bytes()).hexdigest())


def package_file(file, directory):
    # Some local XCFramework builds retain absolute paths in debug symbols.
    # Strip only that metadata, in a temporary copy. Never change DerivedData
    # or remove signatures. verify() still checks the bytes in the final ZIP.
    with file.open('rb') as stream:
        if stream.read(4) != MACHO:
            return file
    data = file.read_bytes()
    if os.fsencode(ROOT) not in data:
        return file
    check_binary(file.name, data)
    stripped = Path(directory) / 'stripped'
    subprocess.run(['/usr/bin/strip', '-S', '-o', str(stripped), str(file)], check=True)
    stripped.chmod(stat.S_IMODE(file.stat().st_mode))
    return stripped


def package(app, output):
    if not app.is_dir() or app.name != 'osu.app':
        raise ValueError('Expected a Release device build named osu.app')
    if output.suffix != '.ipa' or app.resolve() in output.resolve().parents:
        raise ValueError('Choose an .ipa output outside the app bundle')
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as directory:
        temporary = Path(directory) / 'Osu.ipa'
        with ZipFile(temporary, 'w', compression=ZIP_DEFLATED) as archive:
            for file in sorted(app.rglob('*')):
                if file.is_symlink():
                    raise ValueError(f'Unexpected link: {file.relative_to(app)}')
                if file.is_file() and file.name != '.DS_Store':
                    archive.write(package_file(file, directory), f'{HOST}/{file.relative_to(app)}')
        verify(temporary)
        temporary.replace(output)
    print('Ready for signing:', output)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group()
    source.add_argument('--app', type=Path, help='Package an existing unsigned Release-iphoneos/osu.app')
    source.add_argument('--verify', type=Path, help='Check an unsigned IPA without building')
    parser.add_argument('--output', type=Path, default=BUILD / 'Osu-unsigned.ipa')
    args = parser.parse_args()
    try:
        if args.verify:
            verify(args.verify)
        else:
            package(args.app or build(), args.output)
    except subprocess.CalledProcessError as error:
        parser.exit(1, f'{Path(error.cmd[0]).name} failed (exit {error.returncode}). See the build log above.\n')
    except (BadZipFile, KeyError, OSError, ValueError, struct.error, plistlib.InvalidFileException) as error:
        parser.exit(1, f'IPA check failed: {error}\n')
