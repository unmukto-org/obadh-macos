# dmgbuild settings for dist/Obadh.dmg. scripts/package.sh passes the signed app
# as -D app=... and the background as -D background=...
#
# The installer is named "Install Obadh" and the window has no Applications
# shortcut, so nothing invites dragging it anywhere. Opening it runs setup, which
# copies the input method it carries to /Library/Input Methods/Obadh.app.
#
# The window and icon position match scripts/render-dmg-background.swift.

app = defines["app"]  # noqa: F821, provided by dmgbuild
name = "Install Obadh.app"  # the installer's file name, as built

format = "UDZO"
files = [(app, name)]
symlinks = {}
# No hide_extensions: it sets Finder info on the bundle, which breaks its signature
# ("resource fork, Finder information, or similar detritus not allowed").

background = defines["background"]  # noqa: F821
# Finder's window size includes the title bar.
window_rect = ((200, 160), (560, 440))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False

icon_size = 128
text_size = 13
icon_locations = {name: (280, 150)}
