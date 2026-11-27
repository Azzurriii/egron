# dmgbuild settings for the Egron disk image.
# Run through scripts/release.sh, which passes -D app=... -D background=... -D volume_icon=...
# Icon positions must match ICON_Y, APP_X and APPS_X in make_background.py.
import os.path

app = defines["app"]  # noqa: F821 (dmgbuild injects `defines`)
app_name = os.path.basename(app)

format = "ULMO"  # LZMA; fine since the app needs macOS 26
filesystem = "APFS"
files = [app]
symlinks = {"Applications": "/Applications"}
# No hide_extensions: it sets a FinderInfo flag on the bundle, which breaks `codesign --verify --strict`.
icon = defines["volume_icon"]  # noqa: F821

background = defines["background"]  # noqa: F821
window_rect = ((200, 160), (660, 400))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
show_icon_preview = False
icon_size = 128
text_size = 13
arrange_by = None
icon_locations = {
    app_name: (165, 180),
    "Applications": (495, 180),
}
