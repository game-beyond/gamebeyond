"""Find, or overwrite in place, build-machine paths in an artifact.

usage: build-paths.py scan  <artifact> <build-root>
       build-paths.py scrub <artifact> <build-root>

scan prints every file naming the build root or any /Users/<name>, as UTF-8 or
as wide characters, and fails if there is one. scrub replaces the build root
with a same-length /build path, so no offset or size moves, and prints
"<kind> <file>" per change. Nothing is written if a path sits in code or in
load commands: those need a rebuild or install_name_tool.
"""
import os
import re
import struct
import sys

ENCODINGS = ("utf-8", "utf-16-le", "utf-32-le")
# the prebuilt llvm-mingw runtime carries its public CI runner's path
ALLOWED = "/Users/runner/work/llvm-mingw/"
USER_PATH = "/Users/[A-Za-z0-9._-]"
PE_EXECUTE = 0x20000000
MACHO_INSTRUCTIONS = 0x80000400


def wide(pattern, encoding):
    """a bytes regex for pattern, whose units are single characters or classes"""
    width = len("a".encode(encoding))
    units = re.findall(r"\[[^]]*\]|.", pattern)
    return b"".join(unit.encode() + b"\\x00" * (width - 1) for unit in units)


def files(directory):
    for parent, directories, names in os.walk(directory):
        for name in sorted(names + directories):
            path = os.path.join(parent, name)
            if os.path.islink(path) or os.path.isfile(path):
                yield path


def contents(path):
    if os.path.islink(path):
        return os.readlink(path).encode()
    with open(path, "rb") as handle:
        return handle.read()


def names_build_path(data, root):
    for encoding in ENCODINGS:
        if root.encode(encoding) in data:
            return True
        allowed = ALLOWED.encode(encoding)
        for match in re.finditer(wide(USER_PATH, encoding), data):
            if not data.startswith(allowed, match.start()):
                return True
    return False


def pe_protected(data):
    header = struct.unpack_from("<I", data, 0x3C)[0]
    sections, = struct.unpack_from("<H", data, header + 6)
    optional, = struct.unpack_from("<H", data, header + 20)
    table = header + 24 + optional
    ranges = [(0, table + 40 * sections)]
    for entry in range(table, table + 40 * sections, 40):
        size, offset = struct.unpack_from("<II", data, entry + 16)
        if struct.unpack_from("<I", data, entry + 36)[0] & PE_EXECUTE:
            ranges.append((offset, offset + size))
    return ranges


def macho_protected(data):
    commands, commands_size = struct.unpack_from("<II", data, 16)
    ranges, offset = [(0, 32 + commands_size)], 32
    for _ in range(commands):
        command, size = struct.unpack_from("<II", data, offset)
        if command == 0x19:
            count, = struct.unpack_from("<I", data, offset + 64)
            for section in range(offset + 72, offset + 72 + 80 * count, 80):
                length, start = struct.unpack_from("<QI", data, section + 40)
                if start and struct.unpack_from("<I", data, section + 64)[0] & MACHO_INSTRUCTIONS:
                    ranges.append((start, start + length))
        offset += size
    return ranges


# formats this script does not parse: universal (32- and 64-bit headers),
# 32-bit and big-endian Mach-O, and static archives. A path in one is refused.
UNPARSED = (b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca", b"\xca\xfe\xba\xbf", b"\xbf\xba\xfe\xca",
            b"\xce\xfa\xed\xfe", b"\xfe\xed\xfa\xce", b"\xfe\xed\xfa\xcf")


def protected(data):
    """(kind, ranges that must not change); raises struct.error if truncated"""
    if data[:4] == b"\xcf\xfa\xed\xfe":
        return "macho", macho_protected(data)
    if data[:4] in UNPARSED or data[:8] == b"!<arch>\n":
        return "other", [(0, len(data))]
    if data[:2] == b"MZ" and len(data) >= 0x40:
        header, = struct.unpack_from("<I", data, 0x3C)
        if header + 4 > len(data):
            raise struct.error("PE header past the end")
        if data[header:header + 4] == b"PE\0\0":
            # a CheckSum of 0 means unset: Wine's loader never checks it and
            # every PE shipped today has 0. A set one would go stale: refuse.
            if struct.unpack_from("<I", data, header + 24 + 64)[0]:
                return "pe", [(0, len(data))]
            return "pe", pe_protected(data)
    return "other", []


def scan(directory, root):
    hits = [path for path in files(directory) if names_build_path(contents(path), root)]
    for path in hits:
        print(os.path.relpath(path, directory))
    return 1 if hits else 0


def scrub(directory, root):
    replacement = "/build".ljust(len(root), "/")
    if len(replacement) != len(root):
        sys.exit("build root is shorter than its replacement: " + root)
    needles = [(root.encode(encoding), replacement.encode(encoding)) for encoding in ENCODINGS]
    # first pass: decide, holding one file at a time; nothing is written
    changes, refused = [], 0
    for path in files(directory):
        if os.path.islink(path):
            continue
        data = contents(path)
        if not any(needle in data for needle, _ in needles):
            continue
        try:
            kind, ranges = protected(data)
        except struct.error:
            print("refused: truncated or malformed binary " + path, file=sys.stderr)
            refused += 1
            continue
        for needle, _ in needles:
            position = data.find(needle)
            while position >= 0:
                if any(start < position + len(needle) and position < end for start, end in ranges):
                    print("refused: path in code or headers of " + path, file=sys.stderr)
                    refused += 1
                position = data.find(needle, position + 1)
        changes.append((kind, path))
    if refused:
        return 1
    # second pass: each file written beside itself and renamed over it
    for kind, path in changes:
        edited = contents(path)
        for needle, same_length in needles:
            edited = edited.replace(needle, same_length)
        temporary = path + ".gbe-scrub"
        with open(temporary, "wb") as handle:
            handle.write(edited)
        os.chmod(temporary, os.stat(path).st_mode & 0o7777)
        os.replace(temporary, path)
        print(kind, path)
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 4 or sys.argv[1] not in ("scan", "scrub"):
        sys.exit(__doc__)
    sys.exit({"scan": scan, "scrub": scrub}[sys.argv[1]](sys.argv[2], sys.argv[3].rstrip("/")))
