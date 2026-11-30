"""Build a Win64 GUI PE using GCC/binutils available on Linux.

The program is freestanding C; explicit imports avoid a dependency on a cross SDK.
No third-party binaries are downloaded. Imports/resources are checked after link.
"""
from pathlib import Path
import math
import struct
import subprocess
import tempfile
from coff_object import convert

ROOT = Path(__file__).resolve().parent
IMPORTS = {
    'KERNEL32.dll': ['GetModuleFileNameW', 'GetSystemDirectoryW', 'GetFileAttributesW',
                     'GetCommandLineW', 'LocalFree', 'CreateProcessW', 'CloseHandle',
                     'WaitForSingleObject', 'GetExitCodeProcess', 'ExitProcess'],
    'SHELL32.dll': ['CommandLineToArgvW'],
    'USER32.dll': ['MessageBoxW'],
}


def align(n, boundary=4):
    return (n + boundary - 1) & -boundary


def imports_blob():
    data = bytearray(20 * (len(IMPORTS) + 1))
    descriptors, pointers, fixups = [], {}, []
    for dll, names in IMPORTS.items():
        data.extend(b'\0' * (align(len(data), 8) - len(data)))
        lookup = len(data)
        data.extend(b'\0' * (8 * (len(names) + 1)))
        iat = len(data)
        data.extend(b'\0' * (8 * (len(names) + 1)))
        dll_offset = len(data)
        data.extend(dll.encode() + b'\0')
        for index, name in enumerate(names):
            data.extend(b'\0' * (align(len(data), 2) - len(data)))
            hint_name = len(data)
            data.extend(b'\0\0' + name.encode() + b'\0')
            fixups.extend([(lookup + 8 * index, hint_name, 8), (iat + 8 * index, hint_name, 8)])
            pointers['p' + name] = iat + 8 * index
        descriptors.append((lookup, dll_offset, iat))
    for index, (lookup, dll, iat) in enumerate(descriptors):
        fixups.extend([(index * 20, lookup, 4), (index * 20 + 12, dll, 4), (index * 20 + 16, iat, 4)])
    return data, pointers, fixups


def icon_bitmap():
    width = 32
    pixels = bytearray()
    for y in reversed(range(width)):
        for x in range(width):
            inside = 2 <= x < 30 and 2 <= y < 30
            radius = math.hypot(x - 15.5, y - 25)
            wifi = (y <= 22 and (abs(radius - 8) < 1.2 or abs(radius - 14) < 1.2 or abs(radius - 20) < 1.2))
            wifi |= (x - 15.5) ** 2 + (y - 25) ** 2 < 4
            color = (255, 255, 255, 255) if wifi and inside else ((220, 96, 25, 255) if inside else (0, 0, 0, 0))
            pixels.extend(color)  # BGRA
    header = struct.pack('<IiiHHIIiiII', 40, width, width * 2, 1, 32, 0, len(pixels), 0, 0, 0, 0)
    return header + pixels + bytes(width * width // 8)


def resources_blob():
    manifest = b'''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
<assemblyIdentity version="2.0.0.0" processorArchitecture="amd64" name="WifiOwn" type="win32"/>
<trustInfo xmlns="urn:schemas-microsoft-com:asm.v3"><security><requestedPrivileges>
<requestedExecutionLevel level="asInvoker" uiAccess="false"/>
</requestedPrivileges></security></trustInfo>
<compatibility xmlns="urn:schemas-microsoft-com:compatibility.v1"><application>
<supportedOS Id="{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}"/>
</application></compatibility></assembly>'''
    icon = icon_bitmap()
    group = struct.pack('<HHHBBBBHHIH', 0, 1, 1, 32, 32, 0, 0, 1, 32, len(icon), 1)
    blobs = {3: icon, 14: group, 24: manifest}
    # Numeric resource tree: type -> id=1 -> language=1033 -> data entry.
    data = bytearray(16 + 8 * len(blobs))
    struct.pack_into('<HH', data, 12, 0, len(blobs))
    patches = []
    for i, (kind, content) in enumerate(blobs.items()):
        child = len(data); data.extend(bytes(24))
        struct.pack_into('<II', data, 16 + 8 * i, kind, 0x80000000 | child)
        struct.pack_into('<HHII', data, child + 12, 0, 1, 1, 0x80000000 | (child + 24))
        language = len(data); data.extend(bytes(24))
        struct.pack_into('<HH', data, language + 12, 0, 1)
        entry = len(data)
        struct.pack_into('<II', data, language + 16, 1033, entry)
        data.extend(bytes(16))
        data.extend(bytes(align(len(data)) - len(data)))
        body = len(data); data.extend(content)
        struct.pack_into('<IIII', data, entry, body, len(content), 0, 0)
        patches.append(entry)
        data.extend(bytes(align(len(data)) - len(data)))
    return data, patches


def pe_info(data):
    pe = struct.unpack_from('<I', data, 0x3c)[0]
    assert data[pe:pe + 4] == b'PE\0\0'
    assert struct.unpack_from('<H', data, pe + 4)[0] == 0x8664
    optional = pe + 24
    assert struct.unpack_from('<H', data, optional)[0] == 0x20b
    sections = {}
    section_table = optional + struct.unpack_from('<H', data, pe + 20)[0]
    for index in range(struct.unpack_from('<H', data, pe + 6)[0]):
        offset = section_table + index * 40
        name = data[offset:offset + 8].rstrip(b'\0').decode()
        size, rva, raw_size, raw = struct.unpack_from('<IIII', data, offset + 8)
        sections[name] = (rva, raw, size, raw_size)
    return optional, sections


def run(*args):
    result = subprocess.run(args, capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(f'{args[0]} failed:\n{result.stdout}{result.stderr}')


def build():
    destination = ROOT / 'windows' / 'WifiOwn.exe'
    with tempfile.TemporaryDirectory(prefix='wifi-own-build-') as temp:
        temp = Path(temp)
        imports, pointers, import_patches = imports_blob()
        resources, resource_patches = resources_blob()
        (temp / 'imports.bin').write_bytes(imports)
        (temp / 'resources.bin').write_bytes(resources)
        assembly = ['.section .idata,"aw"', '.balign 8', '.globl wifi_imports', 'wifi_imports:',
                    f'.incbin "{temp / "imports.bin"}"']
        for name, offset in pointers.items():
            assembly += [f'.globl {name}', f'.set {name}, wifi_imports + {offset}']
        assembly += ['.section .rsrc,"a"', '.balign 4', '.globl wifi_resources', 'wifi_resources:',
                     f'.incbin "{temp / "resources.bin"}"', '.section .data,"aw"', '.balign 8',
                     '.quad wifi_imports']  # A real ADDR64 relocation enables ASLR.
        (temp / 'metadata.s').write_text('\n'.join(assembly) + '\n')
        run('gcc', '-c', '-Os', '-std=c11', '-ffreestanding', '-fno-builtin',
            '-fno-stack-protector', '-fno-asynchronous-unwind-tables', '-fno-ident',
            '-fno-tree-loop-distribute-patterns', '-mno-red-zone', '-mabi=ms', '-fshort-wchar',
            '-fPIE', '-Wall', '-Wextra', '-Werror', str(ROOT / 'windows/launcher/Launcher.c'), '-o', str(temp / 'launcher.elf'))
        run('as', '--64', str(temp / 'metadata.s'), '-o', str(temp / 'metadata.elf'))
        for name in ['launcher', 'metadata']:
            convert(temp / (name + '.elf'), temp / (name + '.obj'))
        run('ld', '-mi386pep', '--subsystem', 'windows', '--entry', 'WifiOwnEntry',
            '--image-base', '0x140000000', '--dynamicbase', '--high-entropy-va', '--nxcompat',
            '--no-insert-timestamp', str(temp / 'launcher.obj'), str(temp / 'metadata.obj'), '-o', str(destination))
        symbols = subprocess.check_output(['nm', '-n', str(destination)], text=True)
        addresses = {parts[2]: int(parts[0], 16) for line in symbols.splitlines()
                     if len(parts := line.split()) == 3 and parts[0].strip('0123456789abcdefABCDEF') == ''}
        binary = bytearray(destination.read_bytes())
        optional, sections = pe_info(binary)
        image_base = struct.unpack_from('<Q', binary, optional + 24)[0]
        def raw_for(rva):
            for address, raw, size, raw_size in sections.values():
                if address <= rva < address + max(size, raw_size):
                    return raw + rva - address
            raise ValueError(f'Unmapped RVA {rva:x}')
        import_rva = addresses['wifi_imports'] - image_base
        import_raw = raw_for(import_rva)
        for field, value, width in import_patches:
            struct.pack_into('<Q' if width == 8 else '<I', binary, import_raw + field, import_rva + value)
        resource_rva = addresses['wifi_resources'] - image_base
        resource_raw = raw_for(resource_rva)
        for field in resource_patches:
            value = struct.unpack_from('<I', binary, resource_raw + field)[0]
            struct.pack_into('<I', binary, resource_raw + field, resource_rva + value)
        struct.pack_into('<II', binary, optional + 112 + 8, import_rva, 20 * (len(IMPORTS) + 1))
        struct.pack_into('<II', binary, optional + 112 + 16, resource_rva, len(resources))
        struct.pack_into('<I', binary, optional + 64, 0)
        checksum = 0
        for i in range(0, len(binary), 2):
            word = binary[i] | ((binary[i + 1] if i + 1 < len(binary) else 0) << 8)
            checksum += word
            checksum = (checksum & 0xffff) + (checksum >> 16)
        checksum = (checksum & 0xffff) + (checksum >> 16)
        struct.pack_into('<I', binary, optional + 64, checksum + len(binary))
        destination.write_bytes(binary)
        validate(destination)
        print(f'{destination}: {len(binary)} bytes; Win64 GUI / asInvoker / no console')
    return destination


def validate(path):
    data = Path(path).read_bytes()
    optional, sections = pe_info(data)
    assert struct.unpack_from('<H', data, optional + 68)[0] == 2  # GUI subsystem
    flags = struct.unpack_from('<H', data, optional + 70)[0]
    assert flags & 0x40 and flags & 0x100  # ASLR, DEP
    assert '.reloc' in sections
    assert b'level="asInvoker"' in data
    for dll, names in IMPORTS.items():
        assert dll.encode() + b'\0' in data
        for name in names:
            assert b'\0\0' + name.encode() + b'\0' in data


if __name__ == '__main__':
    build()
