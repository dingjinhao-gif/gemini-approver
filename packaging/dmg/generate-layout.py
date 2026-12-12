"""Regenerate the checked-in Finder window layout."""

from datetime import datetime, timezone
from pathlib import Path

from ds_store import DSStore
from mac_alias import (
    ALIAS_EJECTABLE_DISK,
    ALIAS_HFS_VOLUME_SIGNATURE,
    ALIAS_KIND_FILE,
    ALIAS_NO_CNID,
    Alias,
    TargetInfo,
    VolumeInfo,
)


VOLUME = "GeminiApprover"
BACKGROUND = Path(".background/install.tiff")
WINDOW_WIDTH, WINDOW_HEIGHT = 660, 452
ICON_POSITIONS = {
    "GeminiApprover.app": (178, 210),
    "Applications": (482, 210),
    "使用说明.txt": (180, 318),
    "README.txt": (330, 318),
    "LICENSE": (480, 318),
}


def background_alias():
    # Resolve by volume name and path. Do not embed the build Mac's volume or file IDs.
    date = datetime(2020, 1, 1, tzinfo=timezone.utc)
    volume = VolumeInfo(
        VOLUME, date, ALIAS_HFS_VOLUME_SIGNATURE, ALIAS_EJECTABLE_DISK, 0, b"\0\0",
        posix_path=f"/Volumes/{VOLUME}",
    )
    picture = TargetInfo(
        ALIAS_KIND_FILE, BACKGROUND.name, ALIAS_NO_CNID, ALIAS_NO_CNID,
        date, bytes(4), bytes(4),
        folder_name=BACKGROUND.parent.name,
        carbon_path=":".join((VOLUME, *BACKGROUND.parts)),
        posix_path=f"/{BACKGROUND.as_posix()}",
    )
    return Alias(volume=volume, target=picture).to_bytes()


def main():
    window_options = {
        "WindowBounds": f"{{{{170, 120}}, {{{WINDOW_WIDTH}, {WINDOW_HEIGHT}}}}}",
        "ShowToolbar": False,
        "ShowSidebar": False,
        "ContainerShowSidebar": False,
        "PreviewPaneVisibility": False,
        "ShowStatusBar": False,
        "ShowPathbar": False,
        "ShowTabView": False,
    }
    icon_options = {
        "viewOptionsVersion": 1,
        "backgroundType": 2,
        "backgroundColorRed": 1.0,
        "backgroundColorGreen": 1.0,
        "backgroundColorBlue": 1.0,
        "backgroundImageAlias": background_alias(),
        "arrangeBy": "none",
        "gridOffsetX": 0.0,
        "gridOffsetY": 0.0,
        "gridSpacing": 76.0,
        "scrollPositionX": 0.0,
        "scrollPositionY": 0.0,
        "labelOnBottom": True,
        "showIconPreview": False,
        "showItemInfo": False,
        "iconSize": 88.0,
        "textSize": 13.0,
    }
    output = Path(__file__).with_name("finder-layout.DS_Store")
    with DSStore.open(str(output), "w+") as store:
        store["."]["icvl"] = ("type", b"icnv")
        store["."]["vSrn"] = ("long", 1)
        store["."]["bwsp"] = window_options
        store["."]["icvp"] = icon_options
        for name, center in ICON_POSITIONS.items():
            store[name]["Iloc"] = center


if __name__ == "__main__":
    main()
