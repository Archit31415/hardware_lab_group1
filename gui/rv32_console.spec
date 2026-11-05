# PyInstaller spec for RV32 Console (single-file, windowed). Used by build.bat.
import glob
import importlib.util
import os

# Bundle Qt's plugins explicitly. PyInstaller's PySide6 hook normally does this,
# but it imports PySide6 in a helper process, which fails in a conda environment
# with conda-forge's ICU (see app.py), and the build only logs a warning. Without
# plugins/platforms/qwindows.dll the exe cannot open a window.
qt_plugins = os.path.join(os.path.dirname(importlib.util.find_spec("PySide6").origin), "plugins")
plugin_files = glob.glob(os.path.join(qt_plugins, "platforms", "qwindows.dll")) + \
               glob.glob(os.path.join(qt_plugins, "styles", "*.dll"))
assert plugin_files, "Qt plugins not found in " + qt_plugins

a = Analysis(
    ["app.py"],
    binaries=[(f, "PySide6/plugins/" + os.path.basename(os.path.dirname(f))) for f in plugin_files],
    # numpy is not used; in a conda env it would drag in ~500 MB of Intel MKL
    excludes=["numpy", "tkinter", "PySide6.QtWebEngineCore", "PySide6.QtWebEngineWidgets",
              "PySide6.QtQml", "PySide6.QtQuick", "PySide6.Qt3DCore", "PySide6.QtPdf"],
)

# Leave out conda-forge's ICU (icuuc78.dll / icuuc.dll / icudt / icuin ...): Qt
# must use the ICU that ships with Windows, see the comment at the top of app.py.
a.binaries = [b for b in a.binaries
              if not os.path.basename(b[0]).lower().startswith(("icuuc", "icudt", "icuin", "icuio"))]

pyz = PYZ(a.pure)

exe = EXE(
    pyz,
    a.scripts,
    a.binaries,
    a.datas,
    name="RV32 Console",
    console=False,
    icon="app_icon.ico",
    upx=False,
)
