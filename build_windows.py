"""Create the Windows distribution; requires GCC and GNU binutils."""
from hashlib import sha256
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED
import shutil
from build_launcher import build as build_native

ROOT = Path(__file__).resolve().parent
FILES = ['WifiOwn.exe', 'Launch.cmd', 'Debug.cmd', 'Start.ps1', 'Core.ps1', 'Desktop.ps1',
         'NativeWifi.cs', 'Test.ps1', 'README.md', 'launcher/Launcher.c']


def build():
    build_native()
    archive = ROOT / 'WifiOwn-Windows.zip'
    with ZipFile(archive, 'w', compression=ZIP_DEFLATED) as output:
        for name in FILES:
            path = ROOT / 'windows' / name
            if path.suffix == '.exe':
                output.writestr('WifiOwn/' + name, path.read_bytes())
                continue
            text = path.read_text(encoding='utf-8-sig')
            # Windows PowerShell 5.1 reads BOM-less scripts as ANSI. Preserve Russian.
            if path.suffix in {'.ps1', '.cs'}:
                data = text.replace('\r\n', '\n').replace('\n', '\r\n').encode('utf-8-sig')
            elif path.suffix == '.cmd':
                data = text.replace('\r\n', '\n').replace('\n', '\r\n').encode('ascii')
            else:
                data = text.encode('utf-8')
            path.write_bytes(data)
            output.writestr('WifiOwn/' + name, data)
    with ZipFile(archive) as check:
        assert check.testzip() is None
        assert set(check.namelist()) == {'WifiOwn/' + name for name in FILES}
        for name in FILES:
            assert check.read('WifiOwn/' + name) == (ROOT / 'windows' / name).read_bytes()
    digest = sha256(archive.read_bytes()).hexdigest()
    (ROOT / 'WifiOwn-Windows.sha256').write_text(f'{digest}  {archive.name}\n')
    shutil.copyfile(archive, ROOT / 'WifiOwn-Windows-v2.zip')
    print(f'{archive}: {archive.stat().st_size} bytes')
    print(f'SHA256: {digest}')


def build_project():
    source_files = ['README.md', 'wifi-solutions-analysis.md', 'build_windows.py', 'build_launcher.py',
                    'coff_object.py', 'test_launcher.py', 'check-wifi.sh', 'debug-wifi.sh',
                    'setup-wifi.sh', 'repair-wifi.sh', 'wifi-share', 'wifi-share-runtime',
                    'wifi-share.service', 'test_runtime.py', 'test_repair.py',
                    '.github/workflows/windows.yml', '.gitignore']
    source_files += ['windows/' + name for name in FILES]
    archive = ROOT / 'WifiOwn-project.zip'
    with ZipFile(archive, 'w', compression=ZIP_DEFLATED) as output:
        for name in source_files:
            output.write(ROOT / name, 'WifiOwn-project/' + name)
    with ZipFile(archive) as check:
        assert check.testzip() is None
        assert len(check.namelist()) == len(source_files)
    digest = sha256(archive.read_bytes()).hexdigest()
    (ROOT / 'WifiOwn-project.sha256').write_text(f'{digest}  {archive.name}\n')
    print(f'{archive}: {archive.stat().st_size} bytes')


if __name__ == '__main__':
    build()
    build_project()
