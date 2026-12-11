"""Offline checks of real desktop packaging metadata and Linux build commands."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]

class DesktopReleaseTest(unittest.TestCase):
    def test_linux_builds_keep_native_identity_and_fork_config_scopes(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root/'scripts/release-config').mkdir(parents=True)
            (root/'linux').mkdir()
            shutil.copy(ROOT/'scripts/build-linux-release.sh', root/'scripts')
            shutil.copy(ROOT/'scripts/release-config/bonsai.json', root/'scripts/release-config')
            tools = root/'tools'; tools.mkdir()
            pkg = tools/'pkg-config'; pkg.write_text('#!/bin/sh\nexit 0\n'); pkg.chmod(0o755)
            fvm = tools/'fvm'
            fvm.write_text(f'#!{sys.executable}\n' + r'''import json,os,re,sys
from pathlib import Path
root=Path.cwd()
if sys.argv[1:] == ['flutter','pub','get']: sys.exit(0)
config=(root/'linux/FlavorOverrides.cmake').read_text()
binary=re.search(r'set\(BINARY_NAME "([^"]+)"\)',config)[1]
bundle=root/'build/linux/x64/release/bundle';bundle.mkdir(parents=True)
exe=bundle/binary;exe.write_text('fixture');exe.chmod(0o755)
with (root/'commands.jsonl').open('a') as out:
 out.write(json.dumps({'args':sys.argv[1:], 'native':config})+'\n')
''')
            fvm.chmod(0o755)
            env=dict(os.environ, PATH=str(tools)+os.pathsep+os.environ['PATH'], FVM_BIN=str(fvm))
            result=subprocess.run(['bash',str(root/'scripts/build-linux-release.sh'),
                '--flavors','bonsai,mainnet,testnet','--no-archive'],env=env,capture_output=True,text=True)
            self.assertEqual(result.returncode,0,result.stdout+result.stderr)
            commands=[json.loads(row) for row in (root/'commands.jsonl').read_text().splitlines()]
            self.assertEqual(len(commands),3)
            for command,flavor in zip(commands,['bonsai','mainnet','testnet']):
                self.assertIn('--dart-define=VIZOR_RELEASE_FLAVOR='+flavor,command['args'])
                if flavor=='bonsai':
                    self.assertIn('app.keplr.vizor.bonsai',command['native'])
                    self.assertIn('--dart-define=ZCASH_DEFAULT_NETWORK=test',command['args'])
                    file_arg=next(a for a in command['args'] if a.startswith('--dart-define-from-file='))
                    self.assertTrue(Path(file_arg.split('=',1)[1]).is_file())
                else:
                    self.assertFalse(any(a.startswith('--dart-define-from-file=') for a in command['args']))
                    self.assertIn('--dart-define=ZCASH_DEFAULT_NETWORK='+('test' if flavor=='testnet' else 'main'),command['args'])
            self.assertFalse((root/'linux/FlavorOverrides.cmake').exists())

    def test_all_platforms_select_bonsai_only_from_preview_tags(self):
        for platform in ['macos','linux']:
            source=ROOT/'fastlane'/platform/'Fastfile'
            helper='release_metadata' if platform=='macos' else 'linux_release_metadata'
            flavors='macos_release_flavors' if platform=='macos' else 'linux_release_flavors'
            # Load helpers only; no Fastlane, API, signing, or build calls.
            script='''require 'json'
$LOADED_FEATURES << 'spaceship.rb'
def fastlane_version(*) = nil
def default_platform(*) = nil
def platform(*) = nil
module UI
 def self.user_error!(message) = raise(ArgumentError, message)
end
load ARGV[0]
puts JSON.generate({flavors: send(ARGV[1]), metadata: send(ARGV[2], flavor: 'bonsai')})
'''
            env=dict(os.environ,RELEASE_TAG='release/v1.2.3-bonsai.0',RELEASE_BUILD_NUMBER='123',
                     RELEASE_REPOSITORY='example/wallet',GITHUB_RELEASE_PRERELEASE='true')
            result=subprocess.run(['ruby','-e',script,str(source),flavors,helper],env=env,text=True,capture_output=True)
            self.assertEqual(result.returncode,0,result.stderr)
            data=json.loads(result.stdout)
            self.assertEqual(data['flavors'],['bonsai'])
            self.assertEqual(data['metadata']['zcash_default_network'],'test')
            self.assertTrue(data['metadata']['is_prerelease'])
            if platform=='macos':
                self.assertEqual(data['metadata']['bundle_id'],'com.keplr.vizor.bonsai')
                self.assertEqual(data['metadata']['app_icon_file'],'BonsaiAppIcon')
            else:
                self.assertEqual(data['metadata']['app_id'],'app.keplr.vizor.bonsai')
                self.assertFalse(data['metadata']['update_enabled'])
            env['RELEASE_TAG']='release/v1.2.3'
            env['GITHUB_RELEASE_PRERELEASE']='false'
            result=subprocess.run(['ruby','-e',script,str(source),flavors,helper],env=env,text=True,capture_output=True)
            self.assertNotEqual(result.returncode,0)

if __name__ == '__main__':
    unittest.main()
