# dmgbuild 配置：经典「拖入 Applications」安装窗口
import os

app = defines.get("app")
bg = defines.get("bg")
volicon = defines.get("icon")

format = "UDZO"
filesystem = "HFS+"
size = None

files = [app]
symlinks = {"Applications": "/Applications"}

icon = volicon
icon_size = 96
text_size = 12
icon_locations = {
    os.path.basename(app): (165, 210),
    "Applications": (495, 210),
}
background = bg

window_rect = ((200, 120), (860, 540))
default_view = "icon-view"
show_status_bar = False
show_toolbar = False
show_sidebar = False
show_pathbar = False
show_tab_view = False