"""Test targeted driver rebind, rollback, and undo in an isolated fake system."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent
STUB = r'''#!/usr/bin/python3
import json,os,pathlib,sys
r=pathlib.Path(os.environ['MOCK_ROOT']);name=pathlib.Path(sys.argv[0]).name;a=sys.argv[1:]
with (r/'calls').open('a') as f:f.write(json.dumps([name,*a])+'\n')
if name=='sleep' and os.environ.get('FAIL_STEP')=='rebind':sys.exit(1)
if name=='systemctl' and a[0]=='start' and os.environ.get('FAIL_STEP')=='start' and not (r/'failed').exists():
    (r/'failed').touch();sys.exit(1)
if name=='hostapd_cli':
    if a[-1]=='status':print('state=ENABLED')
    if a[-1]=='all_sta':print('flags=[AUTH][ASSOC][AUTHORIZED]')
'''


class RepairTest(unittest.TestCase):
    def run_case(self, fail='', undo=False):
        with tempfile.TemporaryDirectory(prefix='wifi-repair-test-') as directory:
            root = Path(directory)
            bins = root / 'bin'
            bins.mkdir()
            for name in ['ip', 'systemctl', 'hostapd_cli', 'journalctl', 'sleep']:
                file = bins / name
                file.write_text(STUB)
                file.chmod(0o755)
            config = root / 'etc'
            config.mkdir()
            original = '''WIFI_MAC=7c:dd:90:7c:e7:ba
SSID=WiFi-VM
PASSWORD=TestPassword123456
CHANNEL=6
AP_NETWORK=10.42.0.0/24
AP_GATEWAY=10.42.0.1
AP_CIDR=10.42.0.1/24
DHCP_START=10.42.0.20
DHCP_END=10.42.0.200
'''
            (config / 'settings').write_text(original)
            installed = root / 'installed'
            installed.mkdir()
            (installed / 'wifi-share-runtime').write_text('old runtime\n')
            (root / 'wifi-share-runtime').write_text('new runtime\n')
            (root / 'debug-wifi.sh').write_text('exit 0\n')
            driver = root / 'driver'
            driver.mkdir()
            (driver / 'bind').touch()
            (driver / 'unbind').touch()
            device = root / 'usb/2-1/2-1:1.0'
            device.mkdir(parents=True)
            (device / 'driver').symlink_to(driver)
            (device.parent / 'idVendor').write_text('148f\n')
            (device.parent / 'idProduct').write_text('5370\n')
            radio = root / 'net/wlan-test'
            radio.mkdir(parents=True)
            (radio / 'phy80211').mkdir()
            (radio / 'address').write_text('7c:dd:90:7c:e7:ba\n')
            (radio / 'device').symlink_to(device)
            script = (ROOT / 'repair-wifi.sh').read_text()
            script = script.replace('export PATH=/usr/sbin:/usr/bin:/sbin:/bin', f'export PATH={bins}:/usr/bin:/bin')
            for before, after in [('/etc/wifi-share', str(config)),
                                  ('/usr/local/libexec', str(installed)),
                                  ('/sys/class/net', str(root / 'net')),
                                  ('/sys/bus/usb/drivers/rt2800usb', str(driver)),
                                  ('/root/wifi', str(root))]:
                script = script.replace(before, after)
            file = root / 'repair-wifi.sh'
            file.write_text(script)
            env = dict(os.environ, MOCK_ROOT=str(root), FAIL_STEP=fail)
            result = subprocess.run(['bash', str(file)], env=env, capture_output=True, text=True, timeout=10)
            calls = [json.loads(line) for line in (root / 'calls').read_text().splitlines()]
            self.assertEqual((driver / 'unbind').read_text(), '2-1:1.0')
            # Even if interrupted between unbind and bind, rollback rebinds the adapter.
            self.assertEqual((driver / 'bind').read_text(), '2-1:1.0')
            self.assertIn(['systemctl', 'stop', 'wifi-share.service'], calls)
            if fail:
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual((config / 'settings').read_text(), original)
                self.assertEqual((installed / 'wifi-share-runtime').read_text(), 'old runtime\n')
                self.assertIn(['systemctl', 'start', 'wifi-share.service'], calls)
                self.assertTrue((root / 'wifi-repair-error.txt').exists())
            else:
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn('COMPAT_MODE="1"', (config / 'settings').read_text())
                self.assertEqual((installed / 'wifi-share-runtime').read_text(), 'new runtime\n')
                if undo:
                    result = subprocess.run(['bash', str(file), '--undo'], env=env, capture_output=True, text=True, timeout=10)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertEqual((config / 'settings').read_text(), original)
                    self.assertEqual((installed / 'wifi-share-runtime').read_text(), 'old runtime\n')

    def test_targeted_reset_and_undo(self):
        self.run_case(undo=True)

    def test_rebind_is_restored_on_failure(self):
        self.run_case(fail='rebind')

    def test_service_failure_restores_config(self):
        self.run_case(fail='start')


if __name__ == '__main__':
    unittest.main()
