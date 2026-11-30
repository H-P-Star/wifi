"""Exercise startup failures and rollback without touching the host network."""
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parent
STUB = r'''#!/usr/bin/python3
import json,os,pathlib,signal,sys,time
name=pathlib.Path(sys.argv[0]).name
a=sys.argv[1:]
root=pathlib.Path(os.environ['MOCK_ROOT'])
with (root/'calls').open('a') as f: f.write(json.dumps([name,*a])+'\n')
if name=='ip':
    if a[:5]==['-4','route','show','default']: print('default via 10.0.2.2 dev enp0s3')
    if a[:3]==['-4','-o','addr'] and os.environ.get('SCENARIO')=='busy':
        print('4: wlan-test inet 192.168.99.2/24 scope global wlan-test')
    sys.exit(0)
if name=='sysctl':
    if '-n' in a: print('0')
    sys.exit(0)
if name=='systemctl': sys.exit(0)
if name=='nmcli':
    if '-g' in a: print('yes')
    sys.exit(0)
if name=='iptables':
    a=a[2:] # strip -w 5
    table='filter'
    if a[:1]==['-t']: table=a[1];a=a[2:]
    file=root/'firewall.json'
    state=json.loads(file.read_text()) if file.exists() else {'chains':[], 'rules':[]}
    op,chain=a[:2]; key=[table,chain,*a[2:]]
    if op=='-N':
        if os.environ.get('SCENARIO')=='firewall-fail' and chain=='WFVM_INPUT': sys.exit(2)
        if [table,chain] in state['chains']:sys.exit(1)
        state['chains'].append([table,chain])
    elif op=='-C':sys.exit(0 if key in state['rules'] else 1)
    elif op=='-D':
        if key not in state['rules']:sys.exit(1)
        state['rules'].remove(key)
    elif op in ['-A','-I']:
        if op=='-I':key=[table,chain,*a[3:]]
        state['rules'].append(key)
    elif op=='-F':state['rules']=[r for r in state['rules'] if r[:2]!=[table,chain]]
    elif op=='-X':
        if [table,chain] in state['chains']:state['chains'].remove([table,chain])
    file.write_text(json.dumps(state))
    sys.exit(0)
if name in ['dnsmasq','hostapd']:
    if '--test' in a:sys.exit(0)
    (root/(name+'.pid')).write_text(str(os.getpid()))
    if os.environ.get('SCENARIO')==name+'-fail':time.sleep(.15);sys.exit(9)
    time.sleep(20)
'''


class RuntimeTest(unittest.TestCase):
    def run_case(self, scenario, terminate=False, compatibility=False):
        with tempfile.TemporaryDirectory(prefix='wifi-share-test-') as directory:
            root = Path(directory)
            bins = root / 'bin'
            bins.mkdir()
            for name in ['ip', 'sysctl', 'iptables', 'systemctl', 'nmcli', 'hostapd', 'dnsmasq']:
                file = bins / name
                file.write_text(STUB)
                file.chmod(0o755)
            radio = root / 'net/wlan-test'
            radio.mkdir(parents=True)
            (radio / 'phy80211').mkdir()
            (radio / 'address').write_text('7c:dd:90:7c:e7:ba\n')
            (radio / 'flags').write_text('0x1002\n')
            settings = root / 'settings'
            settings.write_text('''WIFI_MAC=7c:dd:90:7c:e7:ba
SSID=WiFi-VM
PASSWORD=TestPassword123456
CHANNEL=6
AP_NETWORK=10.42.0.0/24
AP_GATEWAY=10.42.0.1
AP_CIDR=10.42.0.1/24
DHCP_START=10.42.0.20
DHCP_END=10.42.0.200
''')
            if compatibility:
                with settings.open('a') as file:
                    file.write('COMPAT_MODE=1\nHOSTAPD_DEBUG=1\n')
            source = (ROOT / 'wifi-share-runtime').read_text()
            source = source.replace('export PATH=/usr/sbin:/usr/bin:/sbin:/bin', f'export PATH={bins}:/usr/bin:/bin')
            source = source.replace('/etc/wifi-share/settings', str(settings))
            source = source.replace('/run/wifi-share', str(root / 'state'))
            source = source.replace('/sys/class/net', str(root / 'net'))
            runtime = root / 'runtime'
            runtime.write_text(source)
            env = dict(os.environ, MOCK_ROOT=str(root), SCENARIO=scenario)
            process = subprocess.Popen(['bash', str(runtime), 'start'], env=env,
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            try:
                if terminate:
                    deadline = time.monotonic() + 5
                    while not (root / 'hostapd.pid').exists() and time.monotonic() < deadline:
                        time.sleep(.02)
                    self.assertTrue((root / 'hostapd.pid').exists())
                    process.send_signal(signal.SIGTERM)
                output, error = process.communicate(timeout=8)
            finally:
                if process.poll() is None:
                    process.kill()
                    process.communicate()
            if terminate:
                self.assertEqual(process.returncode, 0, (output, error))
            else:
                self.assertNotEqual(process.returncode, 0, (output, error))
            calls = [json.loads(line) for line in (root / 'calls').read_text().splitlines()]
            self.assertFalse((root / 'state/runtime').exists())
            firewall = root / 'firewall.json'
            if firewall.exists():
                self.assertEqual(json.loads(firewall.read_text()), {'chains': [], 'rules': []})
            self.assertIn(['nmcli', 'device', 'set', 'wlan-test', 'managed', 'yes'], calls)
            self.assertIn(['sysctl', '-q', '-w', 'net.ipv4.ip_forward=0'], calls)
            self.assertIn(['ip', 'link', 'set', 'wlan-test', 'down'], calls)
            # No global firewall flush or default-route/Ethernet mutation.
            for call in calls:
                if call[0] == 'iptables' and '-F' in call:
                    self.assertTrue(call[call.index('-F') + 1].startswith('WFVM_'))
                if call[0] == 'ip' and any(v in call for v in ['replace', 'del', 'set']):
                    self.assertIn('wlan-test', call)
            if scenario == 'busy':
                self.assertFalse(any(call[0] in ['hostapd', 'dnsmasq'] for call in calls))
            if compatibility:
                config = dict(line.split('=', 1) for line in (root / 'state/hostapd.conf').read_text().splitlines())
                self.assertEqual(config['ieee80211n'], '0')
                self.assertEqual(config['wmm_enabled'], '0')
                self.assertEqual(config['wpa'], '2')
                self.assertEqual(config['rsn_pairwise'], 'CCMP')
                self.assertEqual(config['ssid'], 'WiFi-VM')
                self.assertIn('-d', next(call for call in calls if call[0] == 'hostapd'))

    def test_dns_failure_cleans_up(self):
        self.run_case('dnsmasq-fail')

    def test_radio_failure_cleans_up(self):
        self.run_case('hostapd-fail')

    def test_partial_firewall_failure_cleans_up(self):
        self.run_case('firewall-fail')

    def test_normal_stop_cleans_up(self):
        self.run_case('normal', terminate=True)

    def test_busy_adapter_is_not_reconfigured(self):
        self.run_case('busy')

    def test_compatibility_keeps_wpa2(self):
        self.run_case('hostapd-fail', compatibility=True)


if __name__ == '__main__':
    unittest.main()
