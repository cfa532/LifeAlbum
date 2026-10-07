"""Installer regressions. Optional real-node check: LEPAN_TEST_BINARY=/path/to/Leither.

Service control is isolated from the host: the live check runs only its own
processes in a temporary directory, never installs system services or changes
firewall rules. No private node output is included in test failures.
"""
import json
import os
import plistlib
import re
import sys
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import unittest

if len(sys.argv) > 2 and sys.argv[1] == '--live-binary':
    os.environ['LEPAN_TEST_BINARY'] = sys.argv[2]
    del sys.argv[1:3]

SOURCE = Path(__file__).with_name('lifedrive-install.sh').read_text()
FUNCTIONS = SOURCE.split('\nrunning_pids=$(find_leither_pids)\n', 1)[0]
LAYOUT = SOURCE[SOURCE.index('# Existing installations keep their paths'):SOURCE.index('# Remove the previous top-level JavaScript')]
MOCKS = r'''
leither_service_prerequisites() { :; }
available_storage_gb() { echo 500; }
leither_service_owns_process() { return 0; }
leither_service_pid() { echo 123; }
leither_version() { echo 0.24.47; }
verify_new_node_storage() { return 0; }
wait_for_leither() { echo ready >> "$LEITHER_WORKDIR/events"; }
configure_leither_service() {
  echo start >> "$LEITHER_WORKDIR/events"
  mkdir -p "$LEITHER_WORKDIR/ds"
  printf key > "$LEITHER_WORKDIR/hostkey.cfg"
  if [[ ! -e "$LEITHER_WORKDIR/ds/config" ]]; then
    printf '{"Datastore":{"StorageMax":"10GB"},"untouched":123}' > "$LEITHER_WORKDIR/ds/config"
  fi
}
sudo() { echo restart >> "$LEITHER_WORKDIR/events"; }
install_leither_binary() {
  cat > "$LEITHER_WORKDIR/Leither" <<'BIN'
#!/bin/bash
case "$1" in
 init) printf '{"ServicePort":14800}' > SystemVars.json ;;
 version) printf '{"version":"V0.24.47"}' ;;
esac
BIN
  chmod 700 "$LEITHER_WORKDIR/Leither"
}
'''

class InstallerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='lepan-installer-test-')
        self.base = Path(self.temp.name).resolve()
        self.root = self.base / 'node with spaces'
        self.root.mkdir(mode=0o700)
        self.env = dict(os.environ, LIFEDRIVE_WORKDIR=str(self.root), LIFEDRIVE_STORAGE_MAX_GB='2')

    def tearDown(self):
        self.temp.cleanup()

    def shell(self, body, mocks=MOCKS, success=True):
        script = self.base / 'check.sh'
        script.write_text(FUNCTIONS + '\n' + mocks + '\n' + body)
        with (self.base / 'private.log').open('wb') as log:
            process = subprocess.Popen(['/bin/bash', str(script)], env=self.env, cwd=self.root,
                                       stdout=log, stderr=log, start_new_session=True)
            try:
                process.wait(timeout=120)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
                process.wait()
                self.fail('Installer check timed out; isolated process group stopped')
            result = process
        safe_diagnostics = [line for line in (self.base / 'private.log').read_text(errors='replace').splitlines()
                            if line.startswith(('Leither did not become ready.', 'Pending storage setup belongs',
                                                'Leither startup did not', 'Storage setup marker conflicts'))]
        self.assertEqual(result.returncode == 0, success,
                         'Installer exit status mismatch: ' + '; '.join(safe_diagnostics))

    def seed(self):
        (self.root/'SystemVars.json').write_text('{"ServicePort":14800}')
        (self.root/'hostkey.cfg').write_text('test key')
        (self.root/'.lifedrive-storage-pending').write_text('2\n')
        (self.root/'ds').mkdir()
        (self.root/'ds/config').write_text('{"Datastore":{"StorageMax":"10GB"},"untouched":123}')

    def test_fresh_init_starts_before_datastore_configuration(self):
        self.shell('bootstrap_leither\nfinish_new_node_storage')
        self.assertEqual((self.root/'events').read_text().splitlines(), ['start', 'ready', 'restart', 'ready'])
        self.assertFalse((self.root/'.lifedrive-storage-pending').exists())
        self.assertEqual(json.loads((self.root/'ds/config').read_text()), {'Datastore': {'StorageMax': '2GB'}, 'untouched': 123})

    def test_running_retry_uses_saved_quota(self):
        self.seed()
        self.shell('STORAGE_MAX_GB=""\nfinish_new_node_storage')
        self.assertEqual(json.loads((self.root/'ds/config').read_text())['Datastore']['StorageMax'], '2GB')
        self.assertFalse((self.root/'.lifedrive-storage-pending').exists())

    def test_stopped_retry_applies_quota_before_service_start(self):
        self.seed()
        self.shell('install_leither_binary\nbootstrap_leither')
        self.assertEqual((self.root/'events').read_text().splitlines(), ['start', 'ready'])
        self.assertFalse((self.root/'.lifedrive-storage-pending').exists())
        self.assertEqual(json.loads((self.root/'ds/config').read_text())['Datastore']['StorageMax'], '2GB')

    def test_invalid_datastore_does_not_restart_or_clear_pending(self):
        self.seed()
        (self.root/'ds/config').write_text('{"Datastore":{}}')
        self.shell('finish_new_node_storage', success=False)
        self.assertTrue((self.root/'.lifedrive-storage-pending').exists())
        self.assertFalse((self.root/'events').exists())

    def test_failed_restart_retains_pending_choice(self):
        self.seed()
        self.shell('sudo() { return 1; }\nfinish_new_node_storage', success=False)
        self.assertEqual((self.root/'.lifedrive-storage-pending').read_text(), '2\n')

    def test_failed_readiness_retains_pending_choice(self):
        self.seed()
        self.shell('wait_for_leither() { return 1; }\nfinish_new_node_storage', success=False)
        self.assertTrue((self.root/'.lifedrive-storage-pending').exists())

    def test_unconfirmed_active_quota_retains_pending_choice(self):
        self.seed()
        self.shell('verify_new_node_storage() { return 1; }\nfinish_new_node_storage', success=False)
        self.assertTrue((self.root/'.lifedrive-storage-pending').exists())

    def test_initialized_household_is_not_restarted(self):
        self.seed()
        (self.root/'lifeDrive.households.json').write_text('{}')
        self.shell('finish_new_node_storage', success=False)
        self.assertFalse((self.root/'events').exists())

    def test_upgrade_does_not_restart_pending_node(self):
        self.seed()
        self.shell('UPGRADE_ONLY=1\nfinish_new_node_storage', success=False)
        self.assertFalse((self.root/'events').exists())

    def test_unmanaged_node_is_not_changed(self):
        self.seed()
        self.shell('leither_service_owns_process() { return 1; }\nfinish_new_node_storage', success=False)
        self.assertFalse((self.root/'events').exists())
        self.assertEqual(json.loads((self.root/'ds/config').read_text())['Datastore']['StorageMax'], '10GB')

    def test_oversized_quota_does_not_start_service(self):
        self.env['LIFEDRIVE_STORAGE_MAX_GB'] = '501'
        self.shell('bootstrap_leither', success=False)
        self.assertFalse((self.root/'events').exists())

    def test_fresh_layout_and_repeated_install_back_up_contents(self):
        self.shell(LAYOUT + '\nprintf payload > "$LEITHER_WORKDIR/lifeDrive/main.go"\n' + LAYOUT)
        self.assertEqual((self.root/'lifeDrive').readlink(), Path('lepan/lifeDrive'))
        self.assertEqual((self.root/'lepan/lifeDrive/main.go').read_text(), 'payload')
        backups = list((self.root/'deploy-backups').glob('*/lifeDrive/main.go'))
        self.assertEqual(len(backups), 1)
        self.assertEqual(backups[0].read_text(), 'payload')

    def test_existing_layout_stays_in_place(self):
        (self.root/'lifeDrive').mkdir()
        (self.root/'lifeDrive/main.go').write_text('existing')
        self.shell(LAYOUT)
        self.assertFalse((self.root/'lifeDrive').is_symlink())
        self.assertFalse((self.root/'lepan').exists())

    @unittest.skipUnless(sys.platform == 'darwin', 'macOS launchd configuration')
    def test_macos_autostart_plist(self):
        # Use the real plist generator and validator; intercept privileged writes.
        self.shell(r'''configure_leither_service stopped''', mocks=r'''
leither_service_prerequisites() { :; }
launchctl() { return 1; }
sudo() {
  if [[ "$1" == install ]]; then
    cp "${@: -2:1}" "$LEITHER_WORKDIR/generated.plist"
  else
    printf '%s\n' "$*" >> "$LEITHER_WORKDIR/service-commands"
  fi
}
''')
        with (self.root/'generated.plist').open('rb') as source:
            plist = plistlib.load(source)
        self.assertEqual(plist['ProgramArguments'], [str(self.root/'Leither'), 'run'])
        self.assertEqual(plist['WorkingDirectory'], str(self.root))
        self.assertTrue(plist['RunAtLoad'])
        self.assertTrue(plist['KeepAlive'])
        self.assertEqual((self.root/'service-commands').read_text().splitlines(), [
            'launchctl enable system/uk.inoku.leither',
            'launchctl bootstrap system /Library/LaunchDaemons/uk.inoku.leither.plist'])

    @unittest.skipUnless(os.environ.get('LEPAN_TEST_BINARY'), 'set LEPAN_TEST_BINARY for isolated real-node test')
    def test_real_node_first_start_and_restart(self):
        binary = Path(os.environ['LEPAN_TEST_BINARY']).resolve()
        shutil.copy2(binary, self.root/'Leither')
        # Select an alternate port before bootstrap, retaining the installer marker.
        with (self.base/'init.log').open('wb') as log:
            subprocess.run([str(self.root/'Leither'), 'init', '--port', '14800'], cwd=self.root, stdout=log, stderr=log, check=True)
        (self.root/'.lifedrive-storage-pending').touch()
        live = r'''
leither_service_prerequisites() { :; }
available_storage_gb() { echo 500; }
leither_service_pid() { cat "$LEITHER_WORKDIR/test.pid"; }
start_test_node() {
  (cd "$LEITHER_WORKDIR"; exec "$LEITHER_WORKDIR/Leither" run -Q) >> "$LEITHER_WORKDIR/private-node.log" 2>&1 &
  echo $! > "$LEITHER_WORKDIR/test.pid"
}
cleanup_test_node() {
  if [[ -f "$LEITHER_WORKDIR/test.pid" ]]; then
    # Bound teardown just as a service manager does; this PID belongs only to
    # the isolated test node. Never invoke Leither's global stop command.
    kill -KILL "$(cat "$LEITHER_WORKDIR/test.pid")" 2>/dev/null || true
    wait "$(cat "$LEITHER_WORKDIR/test.pid")" 2>/dev/null || true
  fi
}
trap cleanup_test_node EXIT
configure_leither_service() { start_test_node; }
sudo() {
  [[ "$*" == "launchctl kickstart -k system/uk.inoku.leither" || "$*" == "systemctl restart lifedrive-leither.service" ]] || return 1
  cleanup_test_node
  start_test_node
}
'''
        self.shell(r'''
bootstrap_leither
echo initial-ready > test-stage
before=$(leither_service_pid)
cp hostkey.cfg original-hostkey.cfg
finish_new_node_storage
cmp -s hostkey.cfg original-hostkey.cfg
echo restart-ready > test-stage
[[ "$(leither_service_pid)" != "$before" ]]
./Leither repo stat --json > repo-stat.json
echo stat-read > test-stage
''', mocks=live)
        self.assertFalse((self.root/'.lifedrive-storage-pending').exists())
        self.assertEqual(json.loads((self.root/'ds/config').read_text())['Datastore']['StorageMax'], '2GB')
        output = (self.root/'repo-stat.json').read_text()
        try:
            stat = json.loads(output)
        except json.JSONDecodeError:
            match = re.search(r'^StorageMax:\s*(\d+)\s*$', output, re.MULTILINE)
            self.assertIsNotNone(match, 'Active storage limit missing from repository stats')
            stat = {'StorageMax': match[1]}
        stat = stat.get('data', stat)
        self.assertEqual(int(stat.get('StorageMax', stat.get('storageMax'))), 2000000000)

if __name__ == '__main__':
    unittest.main(verbosity=2)
