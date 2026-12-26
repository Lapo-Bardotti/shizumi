# Layout of the disk image window, read by dmgbuild 2.0.0. release.sh copies its result, layout.DS_Store, so the
# release itself does not need dmgbuild. After a change here, make that file again (docs/development/releasing.md).
import os

folder = defines["folder"]  # noqa: F821
files = [defines["app"]]  # noqa: F821
symlinks = {"Aplicativos": "/Applications"}
background = os.path.join(folder, "window.tiff")
# The height includes the title bar; the picture is 680 x 420.
window_rect = ((240, 240), (680, 448))
icon_locations = {"Shizumi.app": (180, 190), "Aplicativos": (500, 190)}
icon_size = 112
text_size = 13
