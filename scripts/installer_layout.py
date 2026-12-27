"""Bind the installer's single-page Finder layout to the final DMG volume."""

from pathlib import Path
import plistlib
import re
import struct
import sys


def background_alias(original, title):
    # Alias v2 has a fixed header followed by word-aligned tagged fields.
    if len(original) < 150 or original[6:8] != b"\x00\x02":
        raise ValueError("expected a Finder v2 background alias")
    name = title.encode("ascii")
    alias = bytearray(original[:150])
    struct.pack_into(">28p", alias, 10, name)  # Legacy Pascal name, at most 27 bytes.
    replacements = {
        2: name + b":.background:\x00install.svg",
        15: struct.pack(">H", len(title)) + title.encode("utf-16be"),
        18: b"/.background/install.svg",
        19: b"/Volumes/" + name,
    }
    offset = 150
    while True:
        tag, size = struct.unpack_from(">HH", original, offset)
        offset += 4
        value = replacements.pop(tag, original[offset:offset + size])
        offset += size + size % 2
        alias.extend(struct.pack(">HH", tag, len(value)) + value + bytes(len(value) % 2))
        if tag == 0xffff:
            break
    if replacements or offset != len(original):
        raise ValueError("incomplete background alias in installer template")
    struct.pack_into(">H", alias, 4, len(alias))
    return bytes(alias)


def layout_page(data):
    # Resolve the Bud1 block table instead of assuming fixed file offsets.
    # Finder can move both the DSDB header and the leaf during regeneration.
    if data[:8] != b"\x00\x00\x00\x01Bud1":
        raise ValueError("invalid .DS_Store header")
    allocator, length = struct.unpack_from(">II", data, 8)
    allocator += 4
    if allocator + length > len(data):
        raise ValueError("truncated .DS_Store allocator")

    def block(number):
        address, = struct.unpack_from(">I", data, allocator + 8 + 4 * number)
        return 4 + (address & ~31)

    table = data.index(b"\x04DSDB", allocator, allocator + length)
    index, = struct.unpack_from(">I", data, table + 5)
    header = block(index)
    root, depth, count, nodes, size = struct.unpack_from(">5I", data, header)
    page = block(root)
    if (depth, nodes) != (0, 1) or struct.unpack_from(">II", data, page) != (0, count):
        raise ValueError("expected a single Finder leaf at depth zero")
    if page + size > len(data):
        raise ValueError("truncated Finder layout")

    # Finder can leave copies of temporary mount bookmarks after the allocator's
    # 32 free lists. Do not distribute them in a regenerated template.
    end = table + 9
    for _ in range(32):
        entries, = struct.unpack_from(">I", data, end)
        end += 4 + entries * 4
    if end > allocator + length:
        raise ValueError("invalid .DS_Store allocator")
    data[end:allocator + length] = bytes(allocator + length - end)
    return header, page, size


def render(data, title, app, width, height, icon_size, app_x, app_y, link_x, link_y):
    header, page, size = layout_page(data)

    def options(key):
        marker = b"\x00\x00\x00\x01\x00." + key + b"blob"
        start = data.index(marker, page + 8, page + size) + len(marker)
        length, = struct.unpack_from(">I", data, start)
        return plistlib.loads(data[start + 4:start + 4 + length])

    window = options(b"bwsp")
    x, y, _, _ = map(int, re.findall(r"-?\d+", window["WindowBounds"]))
    window["WindowBounds"] = "{{%d, %d}, {%d, %d}}" % (x, y, width, height)
    icons = options(b"icvp")
    icons.update(iconSize=float(icon_size), arrangeBy="none", backgroundType=2,
                 backgroundImageAlias=background_alias(icons["backgroundImageAlias"], title))

    def blob(name, key, value):
        filename = name.encode("utf-16be")
        return (struct.pack(">I", len(filename) // 2) + filename + key + b"blob"
                + struct.pack(">I", len(value)) + value)

    # Keep only portable records. Finder's pBBk/pBB0 bookmarks identify the
    # temporary disk used by --generate-ds-store.
    records = [
        blob(".", b"bwsp", plistlib.dumps(window, fmt=plistlib.FMT_BINARY)),
        blob(".", b"icvp", plistlib.dumps(icons, fmt=plistlib.FMT_BINARY)),
        b"\x00\x00\x00\x01\x00.vSrnlong\x00\x00\x00\x01",
        blob("Applications", b"Iloc", struct.pack(">IIQ", link_x, link_y, 0xffffffffffff0000)),
        blob(app, b"Iloc", struct.pack(">IIQ", app_x, app_y, 0xffffffffffff0000)),
    ]
    leaf = struct.pack(">II", 0, len(records)) + b"".join(records)
    if len(leaf) > size:
        raise ValueError("installer layout exceeds the Finder page size")
    struct.pack_into(">I", data, header + 8, len(records))
    data[page:page + size] = leaf.ljust(size, b"\0")
    return data


if __name__ == "__main__":
    source, destination, volume, app, *geometry = sys.argv[1:]
    try:
        template = bytearray(Path(source).read_bytes())
        Path(destination).write_bytes(render(template, volume, app, *map(int, geometry)))
    except (KeyError, OSError, ValueError, struct.error, plistlib.InvalidFileException) as error:
        sys.exit(f"Cannot prepare installer layout from {source}: {error}")
