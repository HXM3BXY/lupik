# -*- coding: utf-8 -*-
# Оформление окна установки (читает dmgbuild из Build-CI.sh)
import os

app = defines.get('app', 'out/ЛУПИК.app')
appname = os.path.basename(app)
background = defines.get('bg', 'dmg/bg.png')
_icon = defines.get('icon')
if _icon and os.path.exists(_icon):
    icon = _icon

format = 'UDZO'
files = [app]
symlinks = {'Applications': '/Applications'}

default_view = 'icon-view'
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
window_rect = ((200, 120), (660, 420))
icon_size = 112
text_size = 13
arrange_by = None
icon_locations = {
    appname: (170, 190),
    'Applications': (490, 190),
}
