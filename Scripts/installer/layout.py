"""Finder settings read by dmgbuild. Icon positions are in points from the top left."""

from pathlib import Path

files = [defines["app"]]
symlinks = {"Applications": "/Applications"}
icon = "Resources/AppIcon.icns"
background = defines["background"]
window_rect = ((180, 160), (640, 396))
icon_locations = {Path(defines["app"]).name: (168, 204), "Applications": (472, 204)}
icon_size = 124
text_size = 14
filesystem = "APFS"
format = "ULFO"
