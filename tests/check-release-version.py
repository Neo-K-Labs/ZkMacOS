"""Check daily CalVer allocation without creating tags or releases."""
from datetime import date
import importlib.util
import json
from pathlib import Path
import unittest
import sys
import tempfile
from unittest.mock import patch
from contextlib import redirect_stdout
from io import StringIO

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'scripts'))
import build_identity as identity

spec = importlib.util.spec_from_file_location('release_version', root / 'scripts/next-release-version.py')
version = importlib.util.module_from_spec(spec)
spec.loader.exec_module(version)


class ReleaseVersionChecks(unittest.TestCase):
    def test_first_release_and_new_day_start_at_zero(self):
        self.assertEqual(version.next_version([], date(2026, 10, 27)), '202610.27.0')
        self.assertEqual(version.next_version(['202610.27.9'], date(2026, 10, 28)), '202610.28.0')
        self.assertEqual(version.next_version(['202610.31.9'], date(2026, 11, 1)), '202611.01.0')

    def test_numeric_order_gaps_duplicates_and_unrelated_tags(self):
        tags = ['202610.27.0', '202610.27.2', '202610.27.10', '202610.27.2',
                '202610.26.99', 'latest', '202610.27.11-beta', '202610.27.012']
        self.assertEqual(version.next_version(tags, date(2026, 10, 27)), '202610.27.11')

    def test_all_release_and_tag_pages_are_considered(self):
        pages = [
            json.dumps([[{'tag_name': '202610.27.0'}], [{'tag_name': '202610.27.3'}]]),
            json.dumps([[{'name': '202610.27.5'}]]),
        ]
        with patch('sys.argv', ['next-release-version.py']), \
                patch.object(version.subprocess, 'check_output', side_effect=pages) as api, \
                patch.object(version, 'datetime') as clock, redirect_stdout(StringIO()) as output:
            clock.now.return_value.date.return_value = date(2026, 10, 27)
            version.main()
        self.assertEqual(output.getvalue().strip(), '202610.27.6')
        self.assertEqual(str(clock.now.call_args.args[0]), 'America/Toronto')
        self.assertEqual(api.call_count, 2)
        for call in api.call_args_list:
            self.assertIn('--paginate', call.args[0])
            self.assertIn('--slurp', call.args[0])


class BuildIdentityChecks(unittest.TestCase):
    commit = 'a' * 40
    tag = '202612.12.0'

    def manifest(self, tags='', status='', environment=None, existing=''):
        # Model exact refs without creating or changing any tags in a checkout.
        def read(command, **kwargs):
            args = tuple(command[1:])
            return {
                ('rev-parse', '--verify', 'HEAD'): self.commit,
                ('status', '--porcelain', '--untracked-files=normal'): status,
                ('tag', '--points-at', self.commit): tags,
                ('tag', '--list', self.tag): existing,
            }[args]
        with patch.object(identity.subprocess, 'check_output', side_effect=read), \
                patch.object(Path, 'exists', return_value=True):
            return identity.source_metadata(root, environment or {})

    def test_local_builds_require_one_exact_clean_release_tag(self):
        plain = {'app_commit': self.commit}
        self.assertEqual(self.manifest(), plain)
        self.assertEqual(self.manifest('other\n202602.30.0\n202601.01.01\nv202612.12.0'), plain)
        self.assertEqual(self.manifest(self.tag + '\n202612.12.1'), plain)
        for change in (' M edited', 'M  staged', '?? untracked'):
            self.assertEqual(self.manifest(self.tag, change), plain)
        smoke = {'ZKMACOS_RELEASE_BUILD': '1', 'ZKMACOS_VERSION': '202611.30.4', 'ZKMACOS_BUILD_NUMBER': '15'}
        self.assertEqual(self.manifest(environment=smoke), plain)
        self.assertEqual(self.manifest('other\n' + self.tag, environment=smoke), {**plain, 'app_tag': self.tag})

    def test_official_assignment_is_bound_to_verified_source_before_tagging(self):
        env = {'ZKMACOS_RELEASE_COMMIT': self.commit, 'ZKMACOS_VERSION': self.tag,
               'ZKMACOS_RELEASE_BUILD': '1', 'SPARKLE_PUBLIC_ED_KEY': 'fixture'}
        assigned = self.manifest(environment=env)
        self.assertEqual(assigned, {'app_commit': self.commit, 'release_version': self.tag})
        self.assertEqual(self.manifest(self.tag, environment=env, existing=self.tag),
                         {**assigned, 'app_tag': self.tag})
        for overrides in ({'ZKMACOS_RELEASE_COMMIT': 'b' * 40}, {'ZKMACOS_VERSION': '202602.31.0'},
                          {'ZKMACOS_RELEASE_BUILD': '0'}, {'SPARKLE_PUBLIC_ED_KEY': ''}):
            with self.assertRaises(ValueError):
                self.manifest(environment={**env, **overrides})
        with self.assertRaisesRegex(ValueError, 'different commit'):
            self.manifest(environment=env, existing=self.tag)
        with self.assertRaises(ValueError):
            self.manifest(status='?? unexpected', environment=env)

    def test_missing_metadata_cannot_claim_a_release(self):
        with tempfile.TemporaryDirectory() as folder:
            self.assertEqual(identity.source_metadata(Path(folder), {}), {})
            with self.assertRaises(ValueError):
                identity.source_metadata(Path(folder), {'ZKMACOS_RELEASE_COMMIT': self.commit})


if __name__ == '__main__':
    unittest.main()
