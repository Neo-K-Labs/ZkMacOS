"""Describe the launcher's source at packaging time, independently of Sparkle."""
from datetime import datetime
import re
import subprocess


def is_release_tag(tag):
    if not re.fullmatch(r'[0-9]{6}\.[0-9]{2}\.(0|[1-9][0-9]*)', tag):
        return False
    try:
        datetime.strptime(tag[:9], '%Y%m.%d')
    except ValueError:
        return False
    return True


def source_metadata(root, environment):
    def git(*args):
        return subprocess.check_output(['git', *args], cwd=root, text=True,
                                       stderr=subprocess.PIPE).strip()

    # A release job assigns a version before GitHub creates the tag. Only that
    # job supplies the expected source SHA. Release-mode compiler flags alone
    # also occur in development and must not confer a release identity.
    expected = environment.get('ZKMACOS_RELEASE_COMMIT')
    metadata = {}
    try:
        if not (root / '.git').exists():
            raise FileNotFoundError('No project checkout')
        commit = git('rev-parse', '--verify', 'HEAD')
        metadata['app_commit'] = commit
        clean = not git('status', '--porcelain', '--untracked-files=normal')
        tags = [tag for tag in git('tag', '--points-at', commit).splitlines() if is_release_tag(tag)]
        if clean and len(tags) == 1:
            metadata['app_tag'] = tags[0]
        if expected is not None:
            planned = environment.get('ZKMACOS_VERSION', '')
            if (environment.get('ZKMACOS_RELEASE_BUILD') != '1' or not environment.get('SPARKLE_PUBLIC_ED_KEY')
                    or expected != commit or not clean or not is_release_tag(planned)):
                raise ValueError('Release identity requires a clean, matching commit and an assigned CalVer.')
            if git('tag', '--list', planned) and planned not in tags:
                raise ValueError('The assigned release tag points to a different commit.')
            metadata['release_version'] = planned
    except (OSError, subprocess.CalledProcessError) as error:
        if expected is not None:
            raise ValueError('Cannot verify the release source commit.') from error
        # A local source archive or incomplete Git metadata gets a DEV badge.
    return metadata
