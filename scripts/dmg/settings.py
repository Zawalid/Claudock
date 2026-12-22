# dmgbuild settings for the Claudock installer window. Run through scripts/make-dmg.sh.
import os

root = os.environ["CLAUDOCK_ROOT"]
app = os.path.join(root, "build/Claudock.app")

format = "UDZO"
filesystem = "HFS+"
files = [app]
symlinks = {"Applications": "/Applications"}
icon = os.path.join(app, "Contents/Resources/AppIcon.icns")
background = "builtin-arrow"

window_rect = ((240, 160), (660, 448))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False

icon_size = 128
text_size = 13
arrange_by = None
icon_locations = {
    "Claudock.app": (140, 120),
    "Applications": (500, 120),
}
