"""Host-side checks for the native launcher and its Windows PE image."""
import ctypes
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest
import build_launcher

ROOT = Path(__file__).resolve().parent
W = ctypes.c_uint16

def wide(text):
    encoded = text.encode('utf-16le') + b'\0\0'
    return (W * (len(encoded) // 2)).from_buffer_copy(encoded)

def read_wide(array):
    units = list(array)
    end = units.index(0)
    return struct.pack('<' + 'H' * end, *units[:end]).decode('utf-16le')

class Options(ctypes.Structure):
    _fields_ = [(name, ctypes.c_int) for name in ('tray', 'resume', 'restore', 'restore_exit')]

class LauncherTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix='wifi-own-native-test-')
        library = Path(cls.temp.name) / 'launcher.so'
        subprocess.run(['gcc', '-shared', '-fPIC', '-DWIFI_OWN_TEST', '-fshort-wchar', '-Os',
                        '-std=c11', '-Wall', '-Wextra', '-Werror',
                        str(ROOT / 'windows/launcher/Launcher.c'), '-o', str(library)], check=True)
        cls.lib = ctypes.CDLL(str(library))
        cls.lib.WifiOwnParseOptions.argtypes = [ctypes.c_int, ctypes.POINTER(ctypes.POINTER(W)), ctypes.POINTER(Options)]
        cls.lib.WifiOwnBuildCommand.argtypes = [ctypes.POINTER(W)] * 5 + [ctypes.c_uint, ctypes.POINTER(Options)]
        cls.exe = build_launcher.build()

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def parse(self, *arguments):
        buffers = [wide('WifiOwn.exe'), *(wide(a) for a in arguments)]
        argv = (ctypes.POINTER(W) * len(buffers))(*(ctypes.cast(b, ctypes.POINTER(W)) for b in buffers))
        options = Options()
        return self.lib.WifiOwnParseOptions(len(buffers), argv, ctypes.byref(options)), options

    def command(self, options, capacity=2048):
        output = [(W * (capacity + 8))(*([0x7777] * (capacity + 8))) for _ in range(3)]
        result = self.lib.WifiOwnBuildCommand(wide('C:\\Моя папка\\WifiOwn.exe'), wide('C:\\Windows\\System32'),
                                              *output, capacity, ctypes.byref(options))
        for item in output:
            self.assertEqual(list(item)[capacity:], [0x7777] * 8, 'Output buffer overflow')
        return result, output

    def test_default_launch_does_not_start_wifi(self):
        ok, options = self.parse()
        self.assertEqual(ok, 1)
        ok, (_, script, command) = self.command(options)
        self.assertEqual(ok, 1)
        self.assertEqual(read_wide(script), 'C:\\Моя папка\\Start.ps1')
        self.assertIn('-File "C:\\Моя папка\\Start.ps1"', read_wide(command))
        self.assertNotIn('ResumeStart', read_wide(command))
        self.assertNotIn('RestoreSession', read_wide(command))

    def test_startup_is_tray_only(self):
        ok, options = self.parse('--tray')
        self.assertEqual(ok, 1)
        ok, (_, _, command) = self.command(options)
        self.assertEqual(ok, 1)
        self.assertTrue(read_wide(command).endswith(' -Tray'))
        self.assertNotIn('ResumeStart', read_wide(command))

    def test_elevated_actions_are_explicit(self):
        for flag, suffix in [('--resume', ' -ResumeStart'), ('--restore', ' -RestoreSession'),
                             ('--restore-exit', ' -RestoreSession -ExitAfterRestore')]:
            with self.subTest(flag=flag):
                ok, options = self.parse(flag)
                self.assertEqual(ok, 1)
                ok, (_, _, command) = self.command(options)
                self.assertEqual(ok, 1)
                self.assertTrue(read_wide(command).endswith(suffix))

    def test_rejects_unknown_or_mixed_actions(self):
        for flags in [('--anything',), ('-Command', 'bad'), ('--resume', '--restore'),
                      ('--tray', '--resume'), ('--tray', '--restore-exit')]:
            with self.subTest(flags=flags):
                self.assertEqual(self.parse(*flags)[0], 0)

    def test_short_buffer_does_not_overflow(self):
        self.assertEqual(self.command(Options(), capacity=16)[0], 0)

    def test_pe_imports_and_manifest_are_resolvable(self):
        binary = self.exe.read_bytes()
        optional, sections = build_launcher.pe_info(binary)
        self.assertEqual(struct.unpack_from('<H', binary, optional + 68)[0], 2)
        def raw(rva):
            for address, pointer, size, raw_size in sections.values():
                if address <= rva < address + raw_size:
                    return pointer + rva - address
            self.fail(f'Unmapped RVA {rva:x}')
        def string(rva):
            start = raw(rva)
            return binary[start:binary.index(b'\0', start)].decode('ascii')
        import_rva, size = struct.unpack_from('<II', binary, optional + 120)
        descriptor = raw(import_rva)
        actual = {}
        while any(binary[descriptor:descriptor + 20]):
            lookup, _, _, name, iat = struct.unpack_from('<IIIII', binary, descriptor)
            dll = string(name)
            found = []
            for index in range(100):
                item = struct.unpack_from('<Q', binary, raw(lookup) + index * 8)[0]
                target = struct.unpack_from('<Q', binary, raw(iat) + index * 8)[0]
                self.assertEqual(target, item)
                if item == 0: break
                self.assertEqual(item >> 63, 0)
                found.append(string(item + 2))
            actual[dll] = found
            descriptor += 20
        self.assertEqual(actual, build_launcher.IMPORTS)
        self.assertIn(b'level="asInvoker"', binary)
        self.assertNotIn(b'level="requireAdministrator"', binary)
        dump = subprocess.check_output(['objdump', '-p', str(self.exe)], text=True)
        self.assertIn('Windows GUI', dump)
        self.assertIn('GetModuleFileNameW', dump)
        self.assertIn('DIR64', dump)

if __name__ == '__main__':
    unittest.main()
