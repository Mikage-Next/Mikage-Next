#!/usr/bin/env python3
"""Make apps.json, the source that SideStore, LiveContainer and AltStore add.

docs/source/source.json has everything but the versions. Those come from the
published GitHub releases: version, build, minimum iOS, size, hash and privacy
texts are read from each IPA, and what's new from the release's notes.

.github/workflows/source.yml runs this whenever a release changes, and puts the
result on the "source" branch, where the installers read it:
https://raw.githubusercontent.com/Mikage-Next/Mikage-Next/source/apps.json
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import tempfile
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[1]
REPOSITORY = 'Mikage-Next/Mikage-Next'
# Older versions stay installable, and a device too old for the newest one is
# offered the last that runs on it. Every IPA is downloaded, hence a limit.
KEPT_VERSIONS = 5


def version_key(version):
    return [int(number) for number in version.removeprefix('v').split('.')]


def whats_new(notes):
    """What's new as plain text, in Chinese and in English.

    Like the app's update page: Chinese and English are split at the first
    rule, and only the headings and list items under "更新内容" or "What's new"
    are kept. Notes without that section give their first paragraph, because
    SideStore shows "nil" for a version with no text.
    """
    notes = notes.replace('\r\n', '\n')
    halves = re.split(r'^---+\s*$', notes, maxsplit=1, flags=re.M)
    texts = {}
    for language, half in zip(('zh', 'en'), halves):
        section = re.search(r"^##\s+(?:更新内容|What[’']s new)\s*$(.*?)(?=^##\s|\Z)", half, re.M | re.S | re.I)
        if section:
            lines = []
            for line in section[1].splitlines():
                if heading := re.match(r'###\s+(.*)', line):
                    lines += ([''] if lines else []) + [heading[1]]
                elif item := re.match(r'(\s*)[-*]\s+(.*)', line):
                    lines.append('  ' * (len(item[1]) // 2) + '• ' + item[2])
            text = '\n'.join(lines)
        else:
            text = next((part for part in re.split(r'\n\s*\n', half.strip()) if not part.startswith('#')), '')
        text = re.sub(r'\[([^\]]+)\]\([^)]+\)', r'\1', text)
        text = text.replace('**', '').replace('`', '').strip()
        if text:
            texts[language] = text
    return texts


def read_ipa(path, app):
    """The facts an installer checks against the IPA, and its privacy texts."""
    with zipfile.ZipFile(path) as ipa:
        plists = [name for name in ipa.namelist()
                  if re.fullmatch(r'Payload/[^/]+\.app/(PlugIns/[^/]+\.appex/)?Info\.plist', name)]
        infos = [plistlib.loads(ipa.read(name)) for name in sorted(plists, key=len)]
    info = infos[0]
    if info['CFBundleIdentifier'] != app['bundleIdentifier']:
        raise SystemExit(f"{path} is {info['CFBundleIdentifier']}, not {app['bundleIdentifier']}")
    privacy = {key: text for i in infos for key, text in i.items() if key.endswith('UsageDescription')}
    with open(path, 'rb') as file:
        digest = hashlib.file_digest(file, 'sha256').hexdigest()
    return {
        'version': info['CFBundleShortVersionString'],
        'buildVersion': info['CFBundleVersion'],
        'size': os.path.getsize(path),
        'sha256': digest,
        'minOSVersion': info['MinimumOSVersion'],
    }, privacy


def in_all_languages(texts):
    """One text for SideStore and LiveContainer; only AltStore picks a language."""
    return '\n\n---\n\n'.join(texts.values())


def published_releases():
    request = urllib.request.Request(f'https://api.github.com/repos/{REPOSITORY}/releases?per_page=100')
    if token := os.environ.get('GH_TOKEN'):
        request.add_header('Authorization', f'Bearer {token}')
    with urllib.request.urlopen(request) as response:
        releases = json.load(response)
    for release in releases:
        if release['draft'] or release['prerelease'] or not re.fullmatch(r'v\d+(\.\d+)+', release['tag_name']):
            continue
        asset = next((a for a in release['assets'] if a['name'].endswith('.ipa')), None)
        if asset:
            yield release, asset


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('-o', '--output', type=Path, default=Path('apps.json'))
    args = parser.parse_args()

    source = json.loads((ROOT / 'docs/source/source.json').read_text(encoding='utf-8'))
    app = source['apps'][0]
    app['localizedDescription'] = in_all_languages(app['localizedDescriptions'])

    # The installers take the first version that the device can run.
    releases = sorted(published_releases(), key=lambda r: version_key(r[0]['tag_name']), reverse=True)
    versions, privacy = [], {}
    with tempfile.TemporaryDirectory() as folder:
        for release, asset in releases[:KEPT_VERSIONS]:
            path = Path(folder) / 'app.ipa'
            urllib.request.urlretrieve(asset['browser_download_url'], path)
            facts, texts = read_ipa(path, app)
            if f"v{facts['version']}" != release['tag_name']:
                raise SystemExit(f"{release['tag_name']} holds version {facts['version']}")
            privacy = {**texts, **privacy}
            version = {**facts, 'date': release['published_at'], 'downloadURL': asset['browser_download_url']}
            if news := whats_new(release['body'] or ''):
                version['localizedDescription'] = in_all_languages(news)
                version['localizedDescriptions'] = news
            versions.append(version)
    if not versions:
        raise SystemExit('There is no release with an IPA.')

    app['versions'] = versions
    # The IPA is unsigned, so it has no entitlements to declare.
    app['appPermissions'] = {'entitlements': [], 'privacy': privacy}
    args.output.write_text(json.dumps(source, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print(f"{args.output}: {', '.join(v['version'] for v in versions)}")


if __name__ == '__main__':
    main()
