"""Check the editable catalogs, or also verify a built simulator .app or offline .ipa."""
import argparse
from collections import Counter
import json
from pathlib import Path
import plistlib
import re
import zipfile

ROOT = Path(__file__).resolve().parents[1]
LANGUAGES = 'zh-Hans zh-Hant en ja de ko fr th ru es pt-BR it vi id tr pl nl uk ar'.split()
BUNDLES = ['', 'PlugIns/MimiBroadcast.appex/', 'PlugIns/OsuSubtitles.appex/']


def unique(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError('Duplicate key in catalog')
    return result


def check_catalogs():
    translations = {p.stem: json.loads(p.read_text(encoding='utf-8'), object_pairs_hook=unique)
                    for p in (ROOT / 'native/locales').glob('*.json')}
    assert set(translations) == set(LANGUAGES)
    ios = ROOT / 'native/ios'
    language_source = (ios / 'InterfaceLanguage.swift').read_text()
    assert re.findall(r'\("([\w-]+)", "', language_source) == LANGUAGES
    files = [*ios.glob('*.swift'), *(ROOT / 'native/widget').glob('*.swift')]
    swift = '\n'.join(path.read_text() for path in files)
    english = translations['en']
    keys = set(re.findall(r'(?:L10n.text|onStatus\?)\("([a-zA-Z]+)"', swift))
    keys.update(['speechPurpose', 'stopped', 'cancelled'])
    assert keys == set(english), keys.symmetric_difference(english)
    for path in files:
        # Native names and authored speech/examples are intentionally independent of UI language.
        if path.name not in {'InterfaceLanguage.swift', 'CaptionExample.swift', 'CloudSampleTest.swift'}:
            assert not re.search(r'"[^"\n]*[一-龥]', path.read_text()), path.name
    for code, values in translations.items():
        assert set(values) == set(english), code
        for key, original in english.items():
            value = values[key]
            assert isinstance(value, str) and value.strip(), (code, key)
            placeholders = r'\{[0-9]+\}'
            assert Counter(re.findall(placeholders, value)) == Counter(re.findall(placeholders, original)), (code, key)
            assert not re.search(r'[{}]', re.sub(placeholders, '', value)), (code, key)
            assert value.count('\n') == original.count('\n'), (code, key)
            assert value.startswith('\n') == original.startswith('\n'), (code, key)
            assert value.endswith('\n') == original.endswith('\n'), (code, key)
        for key in ['usage', 'selectBroadcast', 'missingExtension', 'audioConnecting']:
            assert 'Osu Audio' in values[key], (code, key)
    print(f'Checked {len(english)} messages in {len(translations)} languages')
    return translations


def verify_artifact(translations, read):
    for folder in BUNDLES:
        for code, messages in translations.items():
            prefix = f'{folder}{code}.lproj/'
            assert plistlib.loads(read(prefix + 'Osu.strings')) == messages, (folder, code)
            if not folder:
                info = plistlib.loads(read(prefix + 'InfoPlist.strings'))
                assert info['NSSpeechRecognitionUsageDescription'] == messages['speechPurpose'], code
    print('Verified all three localized targets and the host speech permission strings')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('artifact', type=Path, nargs='?')
    artifact = parser.parse_args().artifact
    catalogs = check_catalogs()
    if artifact and artifact.is_dir():
        verify_artifact(catalogs, lambda name: (artifact / name).read_bytes())
    elif artifact:
        with zipfile.ZipFile(artifact) as archive:
            verify_artifact(catalogs, lambda name: archive.read('Payload/osu.app/' + name))
