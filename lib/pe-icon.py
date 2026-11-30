#!/usr/bin/env python3
"""Extract a Windows executable's icon as an .ico file.

usage: pe-icon.py EXE OUT.ico

Reads the PE resource tree with the standard library only: the first
RT_GROUP_ICON names its RT_ICON members, and an .ico is that directory with
the images appended. macOS reads .ico natively, so nothing is converted.

Exits 0 with the icon written, 2 for a file read in full that carries none,
and 1 when it could not be read, such as one cut short mid-download.
"""
import mmap
import struct
import sys

RT_ICON, RT_GROUP_ICON = 3, 14


def fail(message, status=1):
    sys.stderr.write(f"pe-icon: {message}\n")
    sys.exit(status)


def no_icon(message):
    fail(message, 2)


def main():
    if len(sys.argv) != 3:
        fail("usage: pe-icon.py EXE OUT.ico")
    # Mapped, not read: a game's executable can be hundreds of megabytes and
    # only its headers and resources are looked at.
    with open(sys.argv[1], "rb") as handle:
        try:
            data = mmap.mmap(handle.fileno(), 0, access=mmap.ACCESS_READ)
        except (OSError, ValueError):
            fail("cannot map the file")
    if len(data) >= 2 and data[:2] != b"MZ":
        no_icon("not a Windows executable")
    if len(data) < 0x40:
        fail("cut short")
    pe = struct.unpack_from("<I", data, 0x3C)[0]
    if len(data) < pe + 4:
        fail("cut short")
    if data[pe:pe + 4] != b"PE\0\0":
        no_icon("not a PE image")
    sections = struct.unpack_from("<H", data, pe + 6)[0]
    optional_size = struct.unpack_from("<H", data, pe + 20)[0]
    optional = pe + 24
    magic = struct.unpack_from("<H", data, optional)[0]
    directories = optional + (0x70 if magic == 0x20B else 0x60)
    resource_rva, resource_size = struct.unpack_from("<II", data, directories + 2 * 8)
    if not resource_rva:
        no_icon("no resources")

    table = optional + optional_size
    mapping = []
    for index in range(sections):
        entry = table + index * 40
        virtual_size, virtual_address, raw_size, raw_pointer = struct.unpack_from(
            "<IIII", data, entry + 8)
        mapping.append((virtual_address, max(virtual_size, raw_size), raw_pointer))

    def offset(rva):
        for address, size, pointer in mapping:
            if address <= rva < address + size:
                return pointer + (rva - address)
        fail("resource address outside every section")

    root = offset(resource_rva)

    def entries(directory):
        named, ids = struct.unpack_from("<HH", data, directory + 12)
        for index in range(named + ids):
            name, child = struct.unpack_from("<II", data, directory + 16 + index * 8)
            yield name & 0x7FFFFFFF, child & 0x7FFFFFFF, bool(child & 0x80000000)

    def first_leaf(directory):
        for _, child, is_directory in entries(directory):
            return first_leaf(root + child) if is_directory else root + child
        fail("empty resource directory")

    def leaf_data(leaf):
        rva, size = struct.unpack_from("<II", data, leaf)
        start = offset(rva)
        if len(data) < start + size:
            fail("cut short")
        return data[start:start + size]

    types = {name: root + child for name, child, is_dir in entries(root) if is_dir}
    if RT_GROUP_ICON not in types or RT_ICON not in types:
        no_icon("no icon")
    icons = {name: root + child for name, child, _ in entries(types[RT_ICON])}
    group = leaf_data(first_leaf(types[RT_GROUP_ICON]))
    count = struct.unpack_from("<H", group, 4)[0]

    directory = struct.pack("<HHH", 0, 1, count)
    images = b""
    image_offset = 6 + count * 16
    for index in range(count):
        entry = group[6 + index * 14:6 + index * 14 + 14]
        icon_id = struct.unpack_from("<H", entry, 12)[0]
        if icon_id not in icons:
            fail(f"icon {icon_id} missing")
        image = leaf_data(first_leaf(icons[icon_id]))
        directory += entry[:12] + struct.pack("<I", image_offset)
        images += image
        image_offset += len(image)
    with open(sys.argv[2], "wb") as out:
        out.write(directory + images)


if __name__ == "__main__":
    main()
