"""Writes the .DS_Store that styles the disk image's window: `python3 layout.py <mounted volume> <volume name>`.

Finder keeps a folder's window in that file, so writing it directly needs no Finder scripting, no desktop session and
no automation permission, which the release runner does not have. Standard library only, so there is nothing to
install. The volume must be HFS+ and already hold the app, the Applications link and the background picture.
"""

import os
import plistlib
import struct
import sys

BACKGROUND = ".background.tiff"
# The window's size on the screen, title bar included; the background is drawn for 660 x 400 of content.
WINDOW = "{{200, 120}, {660, 428}}"
ICON_SIZE = 128
TEXT_SIZE = 13
# Icon centres, from the content's top left. InstallerArt.swift draws around these; change them together.
ICONS = {"Vision.app": (170, 200), "Applications": (490, 200)}

# Classic Mac dates count from 1904.
MAC_EPOCH = 2082844800


def pascal(text, size):
    raw = text.encode("mac_roman")[: size - 1]
    return (bytes([len(raw)]) + raw).ljust(size, b"\0")


def utf16(text):
    return struct.pack(">H", len(text.encode("utf-16-be")) // 2) + text.encode("utf-16-be")


def tag(number, value):
    return struct.pack(">HH", number, len(value)) + value + b"\0" * (len(value) % 2)


def alias(mount, volume):
    """A classic alias record to the background, which is how Finder remembers a window's picture."""
    root, picture = os.stat(mount), os.stat(os.path.join(mount, BACKGROUND))
    volume_date = int(root.st_birthtime) + MAC_EPOCH
    file_date = int(picture.st_birthtime) + MAC_EPOCH
    # Version 2, a file; its folder is the volume's root, which is catalog node 2.
    body = struct.pack(">hh", 2, 0) + pascal(volume, 28) + struct.pack(">I2shI", volume_date, b"H+", 0, 2)
    body += pascal(BACKGROUND, 64) + struct.pack(">II", picture.st_ino, file_date) + b"\0" * 8
    body += struct.pack(">hhI2s", -1, -1, 0, b"\0\0") + b"\0" * 10
    body += tag(0, volume.encode("utf-8"))
    body += tag(16, struct.pack(">Q", volume_date << 16))
    body += tag(17, struct.pack(">Q", file_date << 16))
    body += tag(2, f"{volume}:{BACKGROUND}".encode("utf-8"))
    body += tag(14, utf16(BACKGROUND))
    body += tag(15, utf16(volume))
    body += tag(18, f"/{BACKGROUND}".encode("utf-8"))
    body += tag(19, f"/Volumes/{volume}".encode("utf-8"))
    body += tag(0xFFFF, b"")
    return struct.pack(">4sH", b"\0" * 4, len(body) + 6) + body


def record(name, code, kind, value):
    data = utf16(name)
    data = struct.pack(">I", len(data[2:]) // 2) + data[2:] + code + kind
    if kind == b"blob":
        return data + struct.pack(">I", len(value)) + value
    return data + value


def blob(name, code, value):
    return record(name, code, b"blob", value)


def records(mount, volume):
    binary = lambda value: plistlib.dumps(value, fmt=plistlib.FMT_BINARY)
    window = {
        "WindowBounds": WINDOW,
        "ShowToolbar": False,
        "ShowSidebar": False,
        "ShowStatusBar": False,
        "ShowPathbar": False,
        "ShowTabView": False,
        "ContainerShowSidebar": False,
        "PreviewPaneVisibility": False,
        "SidebarWidth": 0,
    }
    view = {
        "viewOptionsVersion": 1,
        "backgroundType": 2,
        "backgroundImageAlias": alias(mount, volume),
        "backgroundColorRed": 1.0,
        "backgroundColorGreen": 1.0,
        "backgroundColorBlue": 1.0,
        "iconSize": float(ICON_SIZE),
        "textSize": float(TEXT_SIZE),
        "labelOnBottom": True,
        "arrangeBy": "none",
        "gridSpacing": 100.0,
        "gridOffsetX": 0.0,
        "gridOffsetY": 0.0,
        "scrollPositionX": 0.0,
        "scrollPositionY": 0.0,
        "showIconPreview": True,
        "showItemInfo": False,
    }
    # Finder reads these as a sorted tree: by name without case, then by code. "." is the volume's own window.
    entries = [
        (".", b"bwsp", blob(".", b"bwsp", binary(window))),
        (".", b"icvl", record(".", b"icvl", b"type", b"icnv")),
        (".", b"icvp", blob(".", b"icvp", binary(view))),
        (".", b"vSrn", record(".", b"vSrn", b"long", struct.pack(">I", 1))),
    ]
    for name, (x, y) in ICONS.items():
        position = struct.pack(">II", x, y) + b"\xff" * 6 + b"\0" * 2
        entries.append((name, b"Iloc", blob(name, b"Iloc", position)))
    entries.sort(key=lambda entry: (entry[0].lower(), entry[1]))
    return [entry[2] for entry in entries]


def store(entries):
    """The file around the records: a "buddy allocator" holding a one-node B-tree.

    Offsets are counted from byte 4. Three blocks are used, each a power of two in size and aligned to it: the tree's
    header (32 bytes at 0x20), the allocator's own table (2 KiB at 0x800) and the one leaf (4 KiB at 0x1000).
    """
    leaf = struct.pack(">II", 0, len(entries)) + b"".join(entries)
    if len(leaf) > 0x1000:
        raise SystemExit("layout: the records no longer fit in one page")
    # Root node is block 2; no levels above it; one node; 4 KiB pages.
    header = struct.pack(">IIIII", 2, 0, len(entries), 1, 0x1000)

    # A block's address is its offset with the base-2 logarithm of its size in the low bits.
    addresses = [0x800 | 11, 0x20 | 5, 0x1000 | 12]
    table = struct.pack(">II", len(addresses), 0)
    table += struct.pack(f">{len(addresses)}I", *addresses).ljust(256 * 4, b"\0")
    table += struct.pack(">IB4sI", 1, 4, b"DSDB", 1)
    # What is left free of the 2 GiB the allocator manages, one list per block size.
    free = {1 << width: [] for width in range(32)}
    for offset in [0x40, 0x80, 0x100, 0x200, 0x400] + [1 << width for width in range(13, 31)]:
        free[offset].append(offset)
    for size in free:
        table += struct.pack(f">I{len(free[size])}I", len(free[size]), *free[size])

    image = bytearray(0x2000)
    image[0:32] = struct.pack(">I4sIII", 1, b"Bud1", 0x800, 0x800, 0x800) + b"\0" * 12
    for offset, data in ((0x20, header), (0x800, table), (0x1000, leaf)):
        image[4 + offset : 4 + offset + len(data)] = data
    return bytes(image[: 4 + 0x2000].ljust(4 + 0x2000, b"\0"))


def main():
    if len(sys.argv) != 3:
        raise SystemExit("usage: layout.py <mounted volume> <volume name>")
    mount, volume = sys.argv[1], sys.argv[2]
    for name in list(ICONS) + [BACKGROUND]:
        if not os.path.lexists(os.path.join(mount, name)):
            raise SystemExit(f"layout: {name} is not on the volume at {mount}")
    if len(volume.encode("mac_roman")) > 27:
        raise SystemExit(f"layout: the volume name {volume!r} is longer than an alias can hold")
    with open(os.path.join(mount, ".DS_Store"), "wb") as file:
        file.write(store(records(mount, volume)))


if __name__ == "__main__":
    main()
