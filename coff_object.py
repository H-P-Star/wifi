"""Strict ELF64-to-AMD64-COFF conversion for this freestanding launcher.

Only ordinary allocated sections and ADDR64/ADDR32/PC32/PLT32 are accepted.
ELF RELA addends become COFF inline addends; PC32 addends account for P+4.
"""
import struct
from pathlib import Path


def convert(source, destination):
    elf = Path(source).read_bytes()
    assert elf[:6] == b'\x7fELF\x02\x01'
    assert struct.unpack_from('<H', elf, 18)[0] == 62
    table = struct.unpack_from('<Q', elf, 40)[0]
    size, count, names_id = struct.unpack_from('<HHH', elf, 58)
    sections = [struct.unpack_from('<IIQQQQIIQQ', elf, table + i * size) for i in range(count)]
    names_header = sections[names_id]
    names = elf[names_header[4]:names_header[4] + names_header[5]]
    def cstring(data, offset):
        return data[offset:data.index(0, offset)].decode()
    allocated = {i: len([x for x in range(i) if sections[x][2] & 2]) + 1
                 for i in range(count) if sections[i][2] & 2}
    strings = bytearray(b'\0' * 4)
    def long_name(text):
        offset = len(strings)
        strings.extend(text.encode() + b'\0')
        return offset
    def symbol_name(text):
        encoded = text.encode()
        return encoded.ljust(8, b'\0') if len(encoded) <= 8 else struct.pack('<II', 0, long_name(text))
    relocations = {i: [] for i in allocated}
    for h in sections:
        if h[1] == 4 and h[7] in allocated:
            assert h[9] == 24
            for offset in range(h[4], h[4] + h[5], 24):
                address, info, addend = struct.unpack_from('<QQq', elf, offset)
                relocations[h[7]].append((address, info >> 32, info & 0xffffffff, addend))
    sym_header = next(h for h in sections if h[1] == 2)
    sh = sections[sym_header[6]]
    symbol_strings = elf[sh[4]:sh[4] + sh[5]]
    mapping, symbol_records = {}, []
    for original, offset in enumerate(range(sym_header[4], sym_header[4] + sym_header[5], 24)):
        name, info, other, section, value, length = struct.unpack_from('<IBBHQQ', elf, offset)
        kind, binding = info & 15, info >> 4
        if original == 0 or kind == 4 or (section not in allocated and section not in (0, 0xfff1)):
            continue
        text = cstring(symbol_strings, name) if name else cstring(names, sections[section][0])
        section_number = allocated.get(section, -1 if section == 0xfff1 else 0)
        mapping[original] = len(symbol_records)
        auxiliary = int(kind == 3)
        symbol_records.append(struct.pack('<8sIhHBB', symbol_name(text), value, section_number,
                                          0x20 if kind == 2 else 0, 2 if binding else 3, auxiliary))
        if auxiliary:
            symbol_records.append(struct.pack('<IHHIhBBH', sections[section][5], len(relocations[section]), 0, 0, 0, 0, 0, 0))
    payload = bytearray(20 + 40 * len(allocated))
    headers = []
    for original, number in allocated.items():
        h = sections[original]
        name = cstring(names, h[0])
        contents = bytearray(elf[h[4]:h[4] + h[5]]) if h[1] != 8 else bytearray()
        converted = []
        for offset, symbol, kind, addend in relocations[original]:
            assert symbol in mapping, (name, symbol)
            if kind in (2, 4):
                code, fmt, addend = 4, '<i', addend + 4
            elif kind == 1:
                code, fmt = 1, '<Q'
            elif kind == 10:
                code, fmt = 2, '<I'
            else:
                raise ValueError(f'Unsupported relocation {kind} in {name}')
            struct.pack_into(fmt, contents, offset, addend)
            converted.append(struct.pack('<IIH', offset, mapping[symbol], code))
        payload.extend(bytes((-len(payload)) % 4))
        raw = len(payload) if contents else 0
        payload.extend(contents)
        reloc_offset = len(payload) if converted else 0
        payload.extend(b''.join(converted))
        flags = 0x20 | 0x60000000 if h[2] & 4 else (0x80 if h[1] == 8 else 0x40) | 0x40000000
        if h[2] & 1:
            flags |= 0x80000000
        flags |= min(max(h[8], 1).bit_length(), 14) << 20
        section_name = name.encode().ljust(8, b'\0') if len(name.encode()) <= 8 else ('/' + str(long_name(name))).encode().ljust(8, b'\0')
        headers.append(struct.pack('<8sIIIIIIHHI', section_name, 0, 0, h[5], raw,
                                   reloc_offset, 0, len(converted), 0, flags))
    symbol_offset = len(payload)
    payload.extend(b''.join(symbol_records))
    struct.pack_into('<I', strings, 0, len(strings))
    payload.extend(strings)
    struct.pack_into('<HHIIIHH', payload, 0, 0x8664, len(allocated), 0, symbol_offset, len(symbol_records), 0, 0)
    for i, header in enumerate(headers):
        payload[20 + 40 * i:20 + 40 * (i + 1)] = header
    Path(destination).write_bytes(payload)
