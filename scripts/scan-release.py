"""Send the published release DMG to VirusTotal and add its report to the notes."""

import hashlib
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path
from tempfile import TemporaryDirectory
from urllib.error import HTTPError
from urllib.parse import quote, urlsplit
from urllib.request import Request, urlopen


ASSET = 'Zero-K-macOS-arm64.dmg'
API = 'https://www.virustotal.com/api/v3'
START = '<!-- virustotal-dmg:start -->'
END = '<!-- virustotal-dmg:end -->'


def gh_json(*args, data=None):
    return json.loads(subprocess.run(['gh', *args], input=data, text=True, check=True,
                                     stdout=subprocess.PIPE).stdout)


def vt_get(path, key):
    with urlopen(Request(API + path, headers={'x-apikey': key, 'Accept': 'application/json'}), timeout=30) as response:
        return json.load(response)['data']


def submit(dmg, key):
    size = dmg.stat().st_size
    if size > 650_000_000:
        raise ValueError('The DMG exceeds VirusTotal’s 650 MB limit.')
    url = API + '/files' if size <= 32_000_000 else vt_get('/files/upload_url', key)
    destination = urlsplit(url)
    if (destination.hostname is None or
            not (destination.hostname == 'virustotal.com' or destination.hostname.endswith('.virustotal.com')) or
            destination.scheme not in ('http', 'https') or destination.port not in (None, 443) or
            destination.username is not None or destination.password is not None):
        raise ValueError('VirusTotal returned an unexpected upload destination.')
    # Keep the key off the command line and send it only over HTTPS.
    result = subprocess.run(['curl', '--silent', '--show-error', '--fail', '--max-time', '600',
                             '--header', '@-', '--form', f'file=@{dmg}', '--url',
                             destination._replace(scheme='https').geturl()],
                            input=f'x-apikey: {key}\n', text=True, stdout=subprocess.PIPE, check=True)
    return json.loads(result.stdout)['data']['id']


def scan(dmg, sha256, key):
    file_path = f'/files/{sha256}'
    try:
        report = vt_get(file_path, key)['attributes']
    except HTTPError as error:
        if error.code != 404:
            raise
        analysis = submit(dmg, key)
        path = f'/analyses/{quote(analysis, safe="")}'
    else:
        if report.get('last_analysis_date') and report.get('last_analysis_stats'):
            return report['last_analysis_stats']
        path = file_path

    # Space requests for the public API’s four-per-minute limit.
    for _ in range(24):
        time.sleep(30)
        try:
            report = vt_get(path, key)['attributes']
        except HTTPError as error:
            if error.code == 429 or 500 <= error.code <= 599:
                continue
            raise
        if path == file_path and report.get('last_analysis_date') and report.get('last_analysis_stats'):
            return report['last_analysis_stats']
        if report.get('status') == 'completed':
            return report['stats']
    return None


def notes_with_scan(body, sha256, stats):
    link = f'[View the VirusTotal report](https://www.virustotal.com/gui/file/{sha256}/detection)'
    if stats is None:
        summary = 'Analysis is still pending.'
    else:
        malicious = stats.get('malicious', 0)
        suspicious = stats.get('suspicious', 0)
        verdicts = malicious + suspicious + stats.get('harmless', 0) + stats.get('undetected', 0)
        other = sum(stats.values()) - verdicts
        summary = f'{malicious} malicious and {suspicious} suspicious detections across {verdicts} engine verdicts.'
        if other:
            summary += f' {other} engines returned no verdict.'
    section = f'{START}\n### VirusTotal scan\n\n{summary} {link}.\n{END}'
    pattern = re.escape(START) + r'.*?' + re.escape(END)
    if re.search(pattern, body, re.DOTALL):
        return re.sub(pattern, lambda _: section, body, count=1, flags=re.DOTALL)
    return f'{body.rstrip()}\n\n{section}\n'.lstrip('\n')


def main():
    key = os.environ.get('VIRUSTOTAL_API_KEY')
    if not key:
        print('::warning::Set the VIRUSTOTAL_API_KEY repository secret to enable DMG scans.')
        return
    repo, tag = os.environ['GITHUB_REPOSITORY'], os.environ['RELEASE_TAG']
    if not re.fullmatch(r'[0-9]{6}\.[0-9]{2}\.[0-9]+', tag):
        raise ValueError('Expected a published ZkMacOS CalVer tag.')
    endpoint = f'repos/{repo}/releases/tags/{tag}'
    release = gh_json('api', endpoint)
    if release['draft']:
        raise ValueError('Only published DMGs can be submitted.')
    asset = next((item for item in release['assets'] if item['name'] == ASSET and item['state'] == 'uploaded'), None)
    if asset is None:
        raise ValueError('The published release has no ARM64 DMG.')

    with TemporaryDirectory(prefix='zk-release-scan-') as temporary:
        subprocess.run(['gh', 'release', 'download', '--repo', repo, '--dir', temporary,
                        '--pattern', ASSET, '--pattern', ASSET + '.sha256', '--', tag], check=True)
        dmg = Path(temporary) / ASSET
        with dmg.open('rb') as file:
            sha256 = hashlib.file_digest(file, 'sha256').hexdigest()
        checksum = dmg.with_suffix('.dmg.sha256').read_text().split()
        if checksum != [sha256, ASSET] or (asset.get('digest') and asset['digest'] != f'sha256:{sha256}'):
            raise ValueError('The DMG does not match its published checksum.')
        stats = scan(dmg, sha256, key)

    # Read the latest notes so edits made during the scan are preserved.
    release = gh_json('api', endpoint)
    if release['draft'] or not any(
            current['id'] == asset['id'] and current.get('digest') == asset.get('digest')
            for current in release['assets']):
        raise ValueError('The published DMG changed during the scan.')
    body = notes_with_scan(release.get('body') or '', sha256, stats)
    gh_json('api', '--method', 'PATCH', f'repos/{repo}/releases/{release["id"]}', '--input', '-',
            data=json.dumps({'body': body}))
    if stats is None:
        print('::warning::VirusTotal is still analyzing the DMG. Rerun the workflow to refresh the summary.')
    else:
        print(f'Added the VirusTotal scan to {tag}.')


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        # Upload URLs are single-use and need not appear in public job logs.
        if isinstance(error, subprocess.CalledProcessError):
            error = f'{error.cmd[0]} exited with status {error.returncode}.'
        sys.exit(f'Release scan failed: {error}')
