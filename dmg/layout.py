"""Finder window layout for the Cafe disk image.

    layout.py write FOLDER VOLUME_NAME    create FOLDER/.DS_Store
    layout.py check FOLDER VOLUME_NAME    confirm FOLDER/.DS_Store matches

The output depends only on the values below, so repeated builds are identical.
"""
import os
import sys

from ds_store import DSStore
from mac_alias import ALIAS_EJECTABLE_DISK, ALIAS_KIND_FILE, Alias, TargetInfo, VolumeInfo, mac_epoch

BACKGROUND = "background.tiff"  # inside the hidden .background folder
# The height includes the title bar, leaving roughly 440 x 230 points of content.
WINDOW = "{{240, 180}, {440, 260}}"
ICON_SIZE = 80.0
# Icon centres from the top left of the content. Keep in step with background.swift.
ICONS = {"Cafe.app": (116, 88), "Applications": (324, 88)}


def background_alias(volume):
    # Path only: with no file IDs, Finder looks up the picture on the volume by name.
    alias = Alias()
    alias.volume = VolumeInfo(volume.encode(), mac_epoch, b"H+", ALIAS_EJECTABLE_DISK, 0, b"\0\0")
    alias.volume.posix_path = f"/Volumes/{volume}".encode()
    alias.target = TargetInfo(ALIAS_KIND_FILE, BACKGROUND.encode(), 0, 0, mac_epoch, b"\0" * 4, b"\0" * 4)
    alias.target.folder_name = b".background"
    alias.target.posix_path = f"/.background/{BACKGROUND}".encode()
    alias.target.carbon_path = f"{volume}:.background:\0{BACKGROUND}".encode()
    return alias.to_bytes()


def settings(volume):
    window = {
        "WindowBounds": WINDOW,
        "ContainerShowSidebar": False,
        "PreviewPaneVisibility": False,
        "ShowPathbar": False,
        "ShowSidebar": False,
        "ShowStatusBar": False,
        "ShowTabView": False,
        "ShowToolbar": False,
        "SidebarWidth": 0,
    }
    icon_view = {
        "viewOptionsVersion": 1,
        "arrangeBy": "none",
        "iconSize": ICON_SIZE,
        "textSize": 12.0,
        "labelOnBottom": True,
        "showIconPreview": True,
        "showItemInfo": False,
        "gridSpacing": 100.0,
        "gridOffsetX": 0.0,
        "gridOffsetY": 0.0,
        "scrollPositionX": 0.0,
        "scrollPositionY": 0.0,
        "backgroundType": 2,  # picture
        # Finder ignores all icon view settings when these colours are missing.
        "backgroundColorRed": 1.0,
        "backgroundColorGreen": 1.0,
        "backgroundColorBlue": 1.0,
        "backgroundImageAlias": background_alias(volume),
    }
    entries = {
        (".", "vSrn"): (b"long", 1),
        (".", "icvl"): (b"type", b"icnv"),
        (".", "bwsp"): window,
        (".", "icvp"): icon_view,
    }
    entries.update({(name, "Iloc"): position for name, position in ICONS.items()})
    return entries


def main():
    if len(sys.argv) != 4 or sys.argv[1] not in ("write", "check"):
        sys.exit(__doc__)
    action, folder, volume = sys.argv[1:]
    path = os.path.join(folder, ".DS_Store")
    expected = settings(volume)

    if action == "write":
        with DSStore.open(path, "w+") as store:
            for (name, code), value in expected.items():
                store[name][code] = value
        return

    with DSStore.open(path, "r") as store:
        for (name, code), value in expected.items():
            found = store[name][code]
            if (tuple(found[:2]) if code == "Iloc" else found) != value:
                sys.exit(f"Unexpected {code} for {name}: {found!r}")
    for name in [*ICONS, f".background/{BACKGROUND}"]:
        if not os.path.exists(os.path.join(folder, name)):
            sys.exit(f"Missing from the disk image: {name}")


main()
