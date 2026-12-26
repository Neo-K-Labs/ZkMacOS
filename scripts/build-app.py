"""Stage only build outputs and public defaults, then produce the portable app."""
from pathlib import Path
import importlib.util
import json
import os
import plistlib
import shutil
import subprocess
import tarfile
import tempfile
import uuid
import hashlib
import base64
from zipfile import ZipFile

from build_identity import source_metadata

root = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('bundle_libraries', Path(__file__).with_name('bundle-libraries.py'))
libraries = importlib.util.module_from_spec(spec)
spec.loader.exec_module(libraries)
build = root / 'build'
dist = Path(os.environ.get('ZKMACOS_DIST_DIR', root / 'dist')).resolve()
# Local builds without a key can run, but never start an unauthenticated updater.
public_key = os.environ.get('SPARKLE_PUBLIC_ED_KEY', '').strip()
if public_key and len(base64.b64decode(public_key, validate=True)) != 32:
    raise ValueError('SPARKLE_PUBLIC_ED_KEY must be a base64-encoded 32-byte public key.')
dist.mkdir(exist_ok=True)
running = subprocess.check_output(['ps', '-axo', 'comm='], text=True)
if any(line.startswith(str(dist / 'Zero-K.app/Contents') + '/') for line in running.splitlines()):
    raise SystemExit('Close the running Zero-K.app before replacing this build.')
stage = Path(tempfile.mkdtemp(prefix='.app-stage-', dir=dist)) / 'Zero-K.app'
contents = stage / 'Contents'
resources = contents / 'Resources'
frameworks = contents / 'Frameworks'
spring = contents / 'Helpers/Spring.app/Contents'
spring_frameworks = spring / 'Frameworks'
mesa = Path(os.environ.get('MESA_PREFIX', root / 'build/mesa'))
engine_source = root / 'external/recoil'
chobby = root / 'external/chobby'
engine_build = build / 'engine'


def copy(source, target):
    source, target = Path(source), Path(target)
    if source.is_dir():
        shutil.copytree(source, target, dirs_exist_ok=True, ignore=shutil.ignore_patterns('.DS_Store', '*.pdb', '*.so', '*.dll', '*.exe'))
    else:
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)


for directory in ('MacOS', 'Resources/client', 'Resources/licenses', 'Frameworks'):
    (contents / directory).mkdir(parents=True, exist_ok=True)
shutil.copytree(build / 'client-arm64', resources / 'client', dirs_exist_ok=True, ignore=shutil.ignore_patterns('*.pdb'))
copy(build / 'resources', resources / 'data')
copy(engine_build / 'base', resources / 'data/base')
copy(engine_source / 'cont/fonts', resources / 'data/fonts')
copy(root / 'app/defaults', resources / 'defaults')
copy(root / 'app/fontconfig.conf', resources / 'fontconfig.conf')

# Public AI profiles come from Chobby, not from a developer's writable directory.
native_roots = [(engine_build / 'spring', spring / 'MacOS/spring')]
interface = resources / 'data/AI/Interfaces/C/0.1'
copy(engine_source / 'AI/Interfaces/C/data/InterfaceInfo.lua', interface / 'InterfaceInfo.lua')
native_roots.append((engine_build / 'AI/Interfaces/C/data/libAIInterface.dylib', interface / 'libAIInterface.dylib'))
for difficulty in ('Beginner', 'Novice', 'Easy', 'Hard', 'Brutal', 'Normal'):
    profile = '1052188CircuitAI' + difficulty + '64'
    source = chobby / 'LuaMenu/configs/gameConfig/zk/defaultSettings/AI/Skirmish' / profile / 'stable'
    if not source.is_dir():
        if difficulty == 'Normal':
            continue
        raise RuntimeError(f'Missing AI profile {source}')
    target = resources / 'data/AI/Skirmish' / profile / 'stable'
    common = chobby / 'LuaMenu/configs/gameConfig/zk/defaultSettings/AI/Skirmish/1052188CircuitAICommon64/stable'
    copy(common, target)
    copy(source, target)
    native_roots.append((engine_build / 'AI/Skirmish/CircuitAI/data/libSkirmishAI.dylib', target / 'libSkirmishAI.dylib'))

# libEGL pulls in its matching libgallium through dependency discovery.
for name in ('libEGL.1.dylib', 'libvulkan_kosmickrisp.dylib'):
    native_roots.append((mesa / 'lib' / name, spring_frameworks / name))
native_roots += [(Path('/opt/homebrew/opt/sdl3/lib/libSDL3.dylib'), spring_frameworks / 'libSDL3.dylib'),
                 (Path('/opt/homebrew/opt/vulkan-loader/lib/libvulkan.1.dylib'), spring_frameworks / 'libvulkan.1.dylib')]
native_files = libraries.bundle(native_roots, spring_frameworks, 'arm64')
(spring / 'Resources').mkdir()
icd = spring / 'Resources' / 'kosmickrisp_mesa_icd.aarch64.json'
icd.write_text(json.dumps({'file_format_version': '1.0.0', 'ICD': {'library_path': '../Frameworks/libvulkan_kosmickrisp.dylib', 'api_version': '1.3.0'}}, indent=2) + '\n')

helper_roots = []
for file in (build / 'client-arm64').iterdir():
    if libraries.macho(file):
        helper_roots.append((file, resources / 'client' / file.name))
native_files.update(libraries.bundle(helper_roots, resources / 'client', 'arm64'))

# Preserve Sparkle's signed universal binaries, framework layout and symlinks.
# Do not pass these binaries through the engine's dylib relocation/thinning code.
sparkle = root / '.cache/sparkle-2.10.1'
shutil.copytree(sparkle / 'Sparkle.framework', frameworks / 'Sparkle.framework', symlinks=True)
copy(sparkle / 'LICENSE', resources / 'licenses/Sparkle-MIT.txt')
sentry = root / '.cache/sentry-9.38.0/Sentry.xcframework/macos-arm64_arm64e_x86_64'
sentry_flags = ['-F', str(sentry), '-framework', 'Sentry', '-lc++', '-Xlinker', '-ObjC']
copy(sentry / 'Sentry.framework/Resources/PrivacyInfo.xcprivacy', resources / 'PrivacyInfo.xcprivacy')
copy(root / 'app/Sentry-MIT.txt', resources / 'licenses/Sentry-MIT.txt')
launcher_object = build / 'Zero-K-launcher.o'
identity = source_metadata(root, os.environ)
is_release = os.environ.get('ZKMACOS_RELEASE_BUILD') == '1'
release_flags = ['-D', 'ZKMACOS_RELEASE'] if is_release else []
if 'release_version' in identity:
    release_flags += ['-D', 'ZKMACOS_RELEASE_REPORTING']
launcher = root / 'app/Launcher/ZkMacOS'
launcher_sources = sorted(launcher.rglob('*.swift'))
subprocess.run(['swiftc', '-O', '-g', '-whole-module-optimization', '-c',
                '-module-cache-path', str(build / 'swift-cache'), '-target', 'arm64-apple-macos26.0',
                '-framework', 'AppKit', '-F', str(frameworks), '-framework', 'Sparkle', *sentry_flags,
                '-D', 'ZKMACOS_PACKAGED', *release_flags, str(root / 'app/main.swift'),
                *map(str, launcher_sources), '-o', str(launcher_object)], check=True)
subprocess.run(['swiftc', '-target', 'arm64-apple-macos26.0', '-framework', 'AppKit', '-F', str(frameworks), '-framework', 'Sparkle', *sentry_flags,
                '-Xlinker', '-rpath', '-Xlinker', '@loader_path/../Frameworks',
                str(launcher_object), '-o', str(contents / 'MacOS/Zero-K')], check=True)
subprocess.run(['dsymutil', str(contents / 'MacOS/Zero-K'), '-o', str(build / 'Zero-K.app.dSYM')], check=True)
if 'release_version' in identity:
    symbols = build / 'symbols' / identity['release_version']
    symbols.mkdir(parents=True, exist_ok=True)
    copy(build / 'Zero-K.app.dSYM', symbols / 'Zero-K.app.dSYM')
    subprocess.run(['dsymutil', engine_build / 'spring', '-o', symbols / 'Spring.app.dSYM'], check=True)

    def binary_uuid(path):
        return subprocess.check_output(['dwarfdump', '--uuid', path], text=True).split()[1]

    for binary, dsym in [(contents / 'MacOS/Zero-K', 'Zero-K.app.dSYM'), (spring / 'MacOS/spring', 'Spring.app.dSYM')]:
        if binary_uuid(binary) != binary_uuid(symbols / dsym):
            raise RuntimeError(f'Wrong debug symbols for {binary.name}')
asset_info = stage.parent / 'asset-info.plist'
subprocess.run(['xcrun', 'actool', '--compile', str(resources), '--platform', 'macosx',
                '--minimum-deployment-target', '26.0', '--app-icon', 'AppIcon',
                '--output-partial-info-plist', str(asset_info), str(launcher / 'Assets.xcassets')], check=True)
(resources / 'AppIcon.icns').rename(resources / 'Zero-K.icns')
version = os.environ.get('ZKMACOS_VERSION', '0.1.0')
info = {'CFBundleExecutable': 'Zero-K', 'CFBundleIdentifier': 'org.zerok.macos', 'CFBundleName': 'Zero-K',
        'CFBundleDisplayName': 'Zero-K', 'CFBundlePackageType': 'APPL', 'CFBundleShortVersionString': version,
        'CFBundleVersion': os.environ.get('ZKMACOS_BUILD_NUMBER', '1'),
        'LSMinimumSystemVersion': '26.0', 'NSHighResolutionCapable': True,
        'NSPrefersDisplaySafeAreaCompatibilityMode': False,
        'LSArchitecturePriority': ['arm64'],
        'NSHumanReadableCopyright': 'Zero-K contributors; see Resources/licenses'}
# Only Spring should start a gaming session. Sign it before hashing native files.
spring_info = {**info, 'CFBundleIdentifier': 'org.zerok.macos.spring', 'CFBundleExecutable': 'spring',
               'CFBundleName': 'Zero-K Game', 'CFBundleDisplayName': 'Zero-K Game',
               'CFBundleIconFile': 'Zero-K.icns', 'LSApplicationCategoryType': 'public.app-category.strategy-games',
               'LSSupportsGameMode': True}
copy(resources / 'Zero-K.icns', spring / 'Resources/Zero-K.icns')
(spring / 'Info.plist').write_bytes(plistlib.dumps(spring_info))
subprocess.run(['codesign', '--force', '--sign', '-', '--timestamp=none', str(spring.parent)], check=True)
info.update(plistlib.loads(asset_info.read_bytes()))
info['CFBundleIconFile'] = 'Zero-K.icns'
if 'release_version' in identity:
    # Give each packaged artifact its own signed executable digest, even for a rebuild of a tag.
    info['ZKReleaseArtifact'] = str(uuid.uuid4())
if public_key:
    info.update({'SUFeedURL': 'https://github.com/Neo-K-Labs/ZkMacOS/releases/latest/download/appcast.xml',
                 'SUPublicEDKey': public_key, 'SUEnableAutomaticChecks': True,
                 'SUAutomaticallyUpdate': True, 'SUScheduledCheckInterval': 3600,
                 'SUVerifyUpdateBeforeExtraction': True,
                 'SURequireSignedFeed': True})
(contents / 'Info.plist').write_bytes(plistlib.dumps(info))
for source, name in ((root / 'LICENSE', 'ZkMacOS-GPL.txt'),
                    (engine_source / 'LICENSE.html', 'Recoil-GPL.html'),
                    (root / 'external/infrastructure/LICENSE', 'Launcher-GPL.txt'),
                    (root / '.cache/steamworks-2025.164.1/LICENSE.txt', 'Steamworks.NET-MIT.txt'),
                    (engine_source / 'cont/fonts/COPYING', 'FreeSans-license.txt')):
    copy(source, resources / 'licenses' / name)
copy(root / 'THIRD_PARTY.md', resources / 'licenses/THIRD-PARTY.md')
with tarfile.open(root / '.cache/mesa-26.3.0.tar.xz') as archive:
    for member in archive.getmembers():
        parts = Path(member.name).parts[1:]
        if member.isfile() and (parts[:1] == ('licenses',) or parts == ('docs', 'license.rst')):
            target = resources / 'licenses/Mesa' / Path(*parts)
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(archive.extractfile(member).read())
dotnet = Path(shutil.which('dotnet')).resolve().parent
for name in ('LICENSE.txt', 'ThirdPartyNotices.txt'):
    copy(dotnet / name, resources / 'licenses' / ('dotnet-' + name))
copy(root / 'sources.lock.json', resources / 'sources.lock.json')
pins = json.loads((root / 'sources.lock.json').read_text())
port_build = {**identity,
              'app_version': version, 'app_build': info['CFBundleVersion'],
              'engine_version': pins['recoil']['engine_version']}
port_build['build_kind'] = 'release' if is_release else 'development'
for name in ('recoil', 'chobby', 'infrastructure'):
    port_build[name + '_commit'] = subprocess.check_output(
        ['git', 'rev-parse', 'HEAD'], cwd=root / 'external' / name, text=True).strip()
client_manifest = build / 'client-build.json'
if client_manifest.is_file():
    client_build = json.loads(client_manifest.read_text())
    port_build['chobby_version'] = client_build['menu'].removeprefix('Chobby ')
    port_build['chobby_commit'] = client_build['sources']['chobby']['commit']
(resources / 'port-build.json').write_text(json.dumps(port_build, indent=2) + '\n')
copy(root / 'assets.lock.json', resources / 'assets.lock.json')
inventory = []
for target, source in sorted(native_files.items()):
    inventory.append({'path': str(target.relative_to(stage)), 'file': source.name,
                      'sha256': hashlib.sha256(target.read_bytes()).hexdigest()})
    try:
        parts = source.relative_to('/opt/homebrew/Cellar').parts
    except ValueError:
        continue
    keg = Path('/opt/homebrew/Cellar') / parts[0] / parts[1]
    inventory[-1].update({'package': parts[0], 'version': parts[1]})
    notices = list(keg.glob('COPYING*')) + list(keg.glob('LICENSE*')) + list(keg.glob('NOTICE*'))
    notices += list((keg / 'share/doc').glob('**/COPYING*')) + list((keg / 'share/doc').glob('**/LICENSE*'))
    for notice in notices:
        if notice.is_file():
            copy(notice, resources / 'licenses/native' / parts[0] / notice.name)
packages = list((build / 'nuget').rglob('*.nupkg'))
packages += list((Path.home() / '.nuget/packages/newtonsoft.json/13.0.3').glob('*.nupkg'))
for package in packages:
    with ZipFile(package) as archive:
        for name in archive.namelist():
            if Path(name).name.lower().startswith(('license', 'licence', 'notice', 'copying')):
                if name.endswith('/'):
                    continue
                target = resources / 'licenses/nuget' / package.stem / Path(name).name
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(archive.read(name))
(resources / 'native-dependencies.json').write_text(json.dumps(inventory, indent=2) + '\n')
copy(build / 'client-build.json', resources / 'client-build.json')
subprocess.run(['codesign', '--force', '--sign', '-', '--timestamp=none', str(stage)], check=True)
subprocess.run(['codesign', '--verify', '--deep', '--strict', str(stage)], check=True)
target = dist / 'Zero-K.app'
if target.exists():
    shutil.rmtree(target)
stage.rename(target)
shutil.rmtree(stage.parent)
print(f'Built {target}; bundled {len(native_files)} native binaries.')
