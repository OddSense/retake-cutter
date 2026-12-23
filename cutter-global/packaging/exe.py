"""Gives a Windows program another icon, name and version: exe.py in.exe out.exe icon.ico "Name" 1.2.3

Windows keeps those in the program's "resources", a small tree of folders. This writes a new tree into a section of its own
at the end of the file and points the program at it. What the program does stays the same.
"""
import struct, sys

source, target, icon, name, version = sys.argv[1:]
exe = bytearray(open(source, 'rb').read())


def up(n, to):
    return (n + to - 1) // to * to


def version_info():
    def block(key, value=b'', children=b'', text=False):
        head = key.encode('utf-16-le') + b'\0\0'
        head += b'\0' * (-(6 + len(head)) % 4)
        body = value + (b'\0' * (-len(value) % 4) if children else b'') + children
        return struct.pack('<HHH', 6 + len(head) + len(body), len(value) // 2 if text else len(value), 1 if text else 0) + head + body

    def joined(blocks):
        out = b''
        for b in blocks:
            out += b'\0' * (-len(out) % 4) + b
        return out
    a, b, c = (int(n) for n in version.split('.'))
    high, low = a << 16 | b, c << 16
    fixed = struct.pack('<13I', 0xFEEF04BD, 0x10000, high, low, high, low, 0x3F, 0, 0x40004, 1, 0, 0, 0)
    texts = {'FileDescription': name, 'ProductName': name, 'CompanyName': 'OddSense', 'FileVersion': version, 'ProductVersion': version, 'OriginalFilename': name + '.exe'}
    strings = joined([block(k, v.encode('utf-16-le') + b'\0\0', text=True) for k, v in texts.items()])
    info = block('StringFileInfo', children=block('040904b0', children=strings, text=True), text=True)
    var = block('VarFileInfo', children=block('Translation', struct.pack('<HH', 0x409, 1200)), text=True)
    return block('VS_VERSION_INFO', fixed, joined([info, var]))


# What's in there already: kind -> id -> language -> bytes
pe = struct.unpack_from('<I', exe, 0x3C)[0]
sections, optional = struct.unpack_from('<H', exe, pe + 6)[0], struct.unpack_from('<H', exe, pe + 20)[0]
head = pe + 24
assert struct.unpack_from('<H', exe, head)[0] == 0x20B, 'only 64-bit programs'
section_size, file_size = struct.unpack_from('<II', exe, head + 32)
table = head + optional
rows = [list(struct.unpack_from('<8sIIIIIIHHI', exe, table + 40 * n)) for n in range(sections)]


def at(address):
    for r in rows:
        if r[2] <= address < r[2] + max(r[1], r[3]):
            return address - r[2] + r[4]


root = at(struct.unpack_from('<I', exe, head + 112 + 8 * 2)[0])


def read(offset):
    named, plain = struct.unpack_from('<HH', exe, root + offset + 12)
    out = {}
    for n in range(named + plain):
        key, where = struct.unpack_from('<II', exe, root + offset + 16 + 8 * n)
        if key >> 31:
            start = root + (key & 0x7FFFFFFF)
            key = exe[start + 2:start + 2 + 2 * struct.unpack_from('<H', exe, start)[0]].decode('utf-16-le')
        if where >> 31:
            out[key] = read(where & 0x7FFFFFFF)
        else:
            address, size = struct.unpack_from('<II', exe, root + where)
            out[key] = bytes(exe[at(address):at(address) + size])
    return out


tree = read(0)
ICON, GROUP, VERSION, MANIFEST = 3, 14, 16, 24
group = next(iter(tree.get(GROUP, {1: None})))
ico = open(icon, 'rb').read()
count = struct.unpack_from('<H', ico, 4)[0]
images, listing = {}, struct.pack('<HHH', 0, 1, count)
for n in range(count):
    entry = struct.unpack_from('<BBBBHHII', ico, 6 + 16 * n)
    images[n + 1] = {0x409: ico[entry[7]:entry[7] + entry[6]]}
    listing += struct.pack('<BBBBHHIH', *entry[:7], n + 1)
# Without this, Java can't start from a folder with letters in its name that the computer's own language doesn't have.
settings = b'</asmv3:windowsSettings>'
for one in tree[MANIFEST].values():
    for language, text in one.items():
        assert text.count(settings) == 1, 'the manifest looks different now'
        one[language] = text.replace(settings, b'<activeCodePage xmlns="http://schemas.microsoft.com/SMI/2019/WindowsSettings">UTF-8</activeCodePage>' + settings)
tree[ICON], tree[GROUP], tree[VERSION] = images, {group: {0x409: listing}}, {1: {0x409: version_info()}}


# The new tree: folders first, then names, then where each thing is, then the things themselves.
def order(folder):
    return sorted(folder, key=lambda k: (0, k.upper(), 0) if isinstance(k, str) else (1, '', k))


start = up(max(r[2] + max(r[1], r[3]) for r in rows), section_size)
folders, leaves = [tree], []
for folder in folders:
    for k in order(folder):
        if isinstance(folder[k], dict):
            folders.append(folder[k])
        else:
            leaves.append((id(folder), k, folder[k]))
place, spot = {}, 0
for f in folders:
    place[id(f)] = spot
    spot += 16 + 8 * len(f)
names, text = {}, b''
for f in folders:
    for k in f:
        if isinstance(k, str) and k not in names:
            names[k] = spot + len(text)
            text += struct.pack('<H', len(k)) + k.encode('utf-16-le')
text += b'\0' * (-(spot + len(text)) % 8)
entries = spot + len(text)
things = up(entries + 16 * len(leaves), 16)
spots, listing, data = {}, b'', b''
for n, (folder, key, thing) in enumerate(leaves):
    spots[(folder, key)] = entries + 16 * n
    listing += struct.pack('<IIII', start + things + len(data), len(thing), 0, 0)
    data += thing + b'\0' * (-len(thing) % 16)
made = b''
for f in folders:
    texts = sum(isinstance(k, str) for k in f)
    made += struct.pack('<IIHHHH', 0, 0, 0, 0, texts, len(f) - texts)
    for k in order(f):
        made += struct.pack('<II', names[k] | 1 << 31 if isinstance(k, str) else k, place[id(f[k])] | 1 << 31 if isinstance(f[k], dict) else spots[(id(f), k)])
made += text + listing
made += b'\0' * (things - len(made)) + data

assert table + 40 * (sections + 1) <= min(r[4] for r in rows if r[4]), 'no room for another section'
assert struct.unpack_from('<II', exe, head + 112 + 8 * 4) == (0, 0), 'it has a signature, which this would break'
exe += b'\0' * (up(len(exe), file_size) - len(exe))
where, size = len(exe), up(len(made), file_size)
exe += made + b'\0' * (size - len(made))
struct.pack_into('<8sIIIIIIHHI', exe, table + 40 * sections, b'.icons', len(made), start, size, where, 0, 0, 0, 0, 0x40000040)
struct.pack_into('<H', exe, pe + 6, sections + 1)
struct.pack_into('<I', exe, head + 56, up(start + len(made), section_size))
struct.pack_into('<II', exe, head + 112 + 8 * 2, start, len(made))
struct.pack_into('<I', exe, head + 64, 0)
total = sum(struct.unpack(f'<{(len(exe) + 1) // 2}H', bytes(exe) + b'\0' * (len(exe) % 2)))
while total >> 16:
    total = (total & 0xFFFF) + (total >> 16)
struct.pack_into('<I', exe, head + 64, total + len(exe))
open(target, 'wb').write(exe)
