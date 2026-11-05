"""RV32IMF SoC desktop app: calculator and digit recognition over USB-UART.

Run:   python app.py
Build: build.bat   (creates dist\\RV32 Console.exe)
"""

import os
import sys
import time

# Qt6Core.dll imports "icuuc.dll" and expects the copy that ships with Windows.
# Conda environments can contain conda-forge's ICU under that same name (with
# versioned exports), which makes every PySide6 import fail with "procedure
# could not be found". Loading the system copy first makes the loader reuse it.
if sys.platform == "win32":
    import ctypes
    _icu = os.path.join(os.environ.get("SystemRoot", r"C:\Windows"), "System32", "icuuc.dll")
    if os.path.exists(_icu):
        ctypes.WinDLL(_icu)

# In the packaged exe, Qt's plugins are unpacked here (see rv32_console.spec)
if getattr(sys, "frozen", False):
    os.environ["QT_PLUGIN_PATH"] = os.path.join(sys._MEIPASS, "PySide6", "plugins")

from PySide6.QtCore import QSettings, Qt, QTimer
from PySide6.QtGui import QFont, QTextCursor
from PySide6.QtWidgets import (QApplication, QButtonGroup, QComboBox, QFrame,
                               QHBoxLayout, QLabel, QMainWindow,
                               QPlainTextEdit, QPushButton, QScrollArea, QSplitter,
                               QStackedWidget, QVBoxLayout, QWidget)

import style
from calc_tab import CalcTab
from digit_tab import DigitTab
from fpga_loader import FpgaLoader
from serial_link import SerialLink, available_ports

APP_NAME = "RV32 Console"
CONSOLE_HEIGHT = 170

# Each tab needs its own firmware, and the board holds one at a time
TAB_FIRMWARE = ("calc", "nn_demo")
FIRMWARE_NAMES = {"calc": "calculator", "nn_demo": "digit recognition"}

# Line each firmware prints once it is ready for input after configuration
READY_LINES = {
    "calc": "RV32IM + FP32 calculator",
    "nn_demo": "Awaiting Web Serial packets",
}
READY_TIMEOUT_MS = 5000


class MainWindow(QMainWindow):
    def __init__(self):
        super().__init__()
        self.setWindowTitle(APP_NAME)
        self.setMinimumSize(960, 600)
        self.settings = QSettings()

        self.link = SerialLink(self)
        self.link.connected_changed.connect(self._on_connected)
        self.link.line_received.connect(self._on_board_line)
        self.link.raw_received.connect(self._console_rx)
        self.link.raw_sent.connect(self._console_tx)

        self.loader = FpgaLoader(self)
        self.loader.finished.connect(self._on_programmed)
        self._wanted = TAB_FIRMWARE[0]     # firmware the current tab needs
        self._loaded = None                # firmware known to be on the board
        self._switching = None             # firmware being loaded right now
        self._ready_seen = False
        self._switch_started = 0.0
        self._ready_timer = QTimer(self, singleShot=True, interval=READY_TIMEOUT_MS)
        self._ready_timer.timeout.connect(self._on_ready_timeout)
        self._banner_timer = QTimer(self, interval=1000)
        self._banner_timer.timeout.connect(self._update_banner)

        root = QWidget()
        root.setObjectName("root")
        lay = QVBoxLayout(root)
        lay.setContentsMargins(0, 0, 0, 0)
        lay.setSpacing(0)
        lay.addWidget(self._build_topbar())
        lay.addWidget(self._build_banner())

        self.pages = QStackedWidget()
        self.calc = CalcTab(self.link)
        self.digits = DigitTab(self.link)
        for page in (self.calc, self.digits):
            page.status_message.connect(lambda m: self.statusBar().showMessage(m, 6000))
            page.setObjectName("root")
            page.setAttribute(Qt.WA_StyledBackground)
            # scroll instead of clipping when the window is smaller than the page
            scroll = QScrollArea()
            scroll.setWidgetResizable(True)
            scroll.setFrameShape(QFrame.NoFrame)
            scroll.setWidget(page)
            self.pages.addWidget(scroll)

        self.console = QPlainTextEdit()
        self.console.setObjectName("console")
        self.console.setReadOnly(True)
        self.console.setMaximumBlockCount(2000)
        self.console.setVisible(False)

        self.split = split = QSplitter(Qt.Vertical)
        split.setHandleWidth(1)
        split.addWidget(self.pages)
        split.addWidget(self.console)
        split.setCollapsible(0, False)
        lay.addWidget(split, 1)
        self.setCentralWidget(root)

        self.firmware = QLabel("")
        self.statusBar().addPermanentWidget(self.firmware)
        self.statusBar().setSizeGripEnabled(False)

        self.tabs.button(0).setChecked(True)
        self._refresh_ports()
        self._on_connected(False, "")

    # -- top bar ------------------------------------------------------------
    def _build_topbar(self):
        bar = QWidget()
        bar.setObjectName("topbar")
        lay = QHBoxLayout(bar)
        lay.setContentsMargins(24, 0, 16, 0)
        lay.setSpacing(8)

        title = QLabel("RV32IMF SoC")
        title.setObjectName("appTitle")
        lay.addWidget(title)
        lay.addSpacing(28)

        self.tabs = QButtonGroup(self)
        for i, name in enumerate(("Calculator", "Digit recognition")):
            b = QPushButton(name)
            b.setObjectName("tab")
            b.setCheckable(True)
            b.setFocusPolicy(Qt.NoFocus)
            self.tabs.addButton(b, i)
            lay.addWidget(b)
        self.tabs.idClicked.connect(self._select_tab)
        lay.addStretch()

        self.console_btn = QPushButton("Console")
        self.console_btn.setCheckable(True)
        self.console_btn.setToolTip("Show the raw serial traffic")
        self.console_btn.toggled.connect(self._show_console)
        lay.addWidget(self.console_btn)
        lay.addSpacing(12)

        self.port_box = QComboBox()
        self.port_box.setMinimumWidth(220)
        lay.addWidget(self.port_box)
        refresh = QPushButton("Rescan")
        refresh.setToolTip("Look for serial ports again (after plugging in the board)")
        refresh.clicked.connect(self._refresh_ports)
        lay.addWidget(refresh)
        self.connect_btn = QPushButton("Connect")
        self.connect_btn.setObjectName("primary")
        self.connect_btn.setFixedWidth(104)
        self.connect_btn.clicked.connect(self._toggle_connection)
        lay.addWidget(self.connect_btn)
        lay.addSpacing(4)
        self.status_dot = QLabel()
        self.status_dot.setObjectName("statusDot")
        lay.addWidget(self.status_dot)
        return bar

    def _build_banner(self):
        self.banner = QWidget()
        self.banner.setObjectName("fpgaBanner")
        self.banner.setAttribute(Qt.WA_StyledBackground)
        lay = QHBoxLayout(self.banner)
        lay.setContentsMargins(24, 6, 16, 6)
        self.banner_text = QLabel("")
        lay.addWidget(self.banner_text, 1)
        self.retry_btn = QPushButton("Retry")
        self.retry_btn.clicked.connect(self._start_switch)
        lay.addWidget(self.retry_btn)
        self.banner.setVisible(False)
        return self.banner

    def _select_tab(self, i):
        self.tabs.button(i).setChecked(True)
        self.pages.setCurrentIndex(i)
        self._wanted = TAB_FIRMWARE[i]
        if self._switching is None:
            self._start_switch()

    def start_up(self):
        """Connect to the board and load the calculator firmware."""
        if self.port_box.currentData():
            self._toggle_connection()
        self._start_switch()

    # -- firmware switching -------------------------------------------------
    def _start_switch(self):
        firmware = self._wanted
        if firmware == self._loaded:
            self._set_banner(None)
            return
        self._switching = firmware
        self._loaded = None
        self._ready_seen = False
        self._switch_started = time.monotonic()
        self.pages.setEnabled(False)
        self.calc.reset_session()
        self.digits.reset_session()
        self.link.reset_stream()
        self.firmware.setText("")
        self._update_banner()
        self._banner_timer.start()
        self.loader.program(firmware)

    def _update_banner(self):
        seconds = int(time.monotonic() - self._switch_started)
        self._set_banner(f"Loading {FIRMWARE_NAMES[self._switching]} onto the FPGA\u2026  {seconds} s")

    def _set_banner(self, text, error=False):
        self.banner.setVisible(text is not None)
        self.banner_text.setText(text or "")
        self.banner.setProperty("level", "error" if error else "info")
        self.retry_btn.setVisible(error)
        self.banner.style().unpolish(self.banner)
        self.banner.style().polish(self.banner)

    def _on_programmed(self, firmware, ok, message):
        if not ok:
            self._switching = None
            self._banner_timer.stop()
            self.pages.setEnabled(True)
            self._set_banner(f"Could not load {FIRMWARE_NAMES[firmware]}: {message}", error=True)
            return
        if self._ready_seen or not self.link.is_open():
            self._switch_done(firmware)
        else:
            self._ready_timer.start()

    def _on_ready_timeout(self):
        firmware = self._switching
        self._switch_done(firmware)
        self.statusBar().showMessage(f"{FIRMWARE_NAMES[firmware].capitalize()} loaded, but the board "
                                     "printed no start-up message. Press CPU_RESET if it does not respond.",
                                     10000)

    def _switch_done(self, firmware):
        self._ready_timer.stop()
        self._switching = None
        self._loaded = firmware
        self.firmware.setText(f"Firmware: {FIRMWARE_NAMES[firmware]}")
        if self._wanted != firmware:               # tab changed while loading
            self._start_switch()
            return
        self._banner_timer.stop()
        self._set_banner(None)
        self.pages.setEnabled(True)

    # -- connection ---------------------------------------------------------
    def _refresh_ports(self):
        current = self.port_box.currentData() or self.settings.value("serial/port", "")
        self.port_box.clear()
        for name, desc in available_ports():
            self.port_box.addItem(f"{name}  ·  {desc}" if desc else name, name)
        if self.port_box.count() == 0:
            self.port_box.addItem("No serial ports found", None)
        i = self.port_box.findData(current)
        if i >= 0:
            self.port_box.setCurrentIndex(i)

    def _toggle_connection(self):
        if self.link.is_open():
            self.link.close()
            return
        name = self.port_box.currentData()
        if not name:
            self.statusBar().showMessage("No serial port selected. Is the board plugged in and on?", 6000)
            return
        if self.link.open(name):
            self.settings.setValue("serial/port", name)

    def _on_connected(self, is_open, info):
        self.connect_btn.setText("Disconnect" if is_open else "Connect")
        self.connect_btn.setObjectName("" if is_open else "primary")
        self.connect_btn.style().unpolish(self.connect_btn)
        self.connect_btn.style().polish(self.connect_btn)
        self.port_box.setEnabled(not is_open)
        color = style.OK if is_open else style.BORDER_STRONG
        self.status_dot.setText(f"<span style='color:{color}'>●</span>")
        self.status_dot.setToolTip("Connected" if is_open else "Not connected")
        if is_open:
            self.statusBar().showMessage(f"Connected to {info} at 115200 baud.", 8000)
        elif info:
            self.statusBar().showMessage(f"Disconnected: {info}", 8000)

    def _on_board_line(self, line):
        firmware = self._switching
        if firmware is None:
            return
        if "CHECK_EQ FAILED" in line:
            self.statusBar().showMessage("Board self-test failed: " + line, 15000)
        if READY_LINES[firmware] in line:
            self._ready_seen = True
            if not self.loader.is_busy():
                self._switch_done(firmware)

    # -- console ------------------------------------------------------------
    def _show_console(self, visible):
        # grow / shrink the window so the console never squeezes the tabs
        self.console.setVisible(visible)
        if visible:
            total = self.split.height()
            self.split.setSizes([total - CONSOLE_HEIGHT, CONSOLE_HEIGHT])

    def _console_rx(self, text):
        self.console.moveCursor(QTextCursor.End)
        self.console.insertPlainText(text)
        self.console.ensureCursorVisible()

    def _console_tx(self, text):
        self.console.moveCursor(QTextCursor.End)
        self.console.insertPlainText(f"\n→ {text}\n")
        self.console.ensureCursorVisible()


def main():
    QApplication.setOrganizationName("hardware_lab_group1")
    QApplication.setApplicationName(APP_NAME)
    app = QApplication(sys.argv)
    app.styleHints().setColorScheme(Qt.ColorScheme.Light)   # ignore Windows dark mode
    app.setStyle("Fusion")
    app.setFont(QFont("Segoe UI", 10))
    app.setStyleSheet(style.STYLESHEET)
    w = MainWindow()
    if "--no-program" not in sys.argv:             # opens the app without touching the board
        QTimer.singleShot(0, w.start_up)
    avail = app.primaryScreen().availableGeometry()
    if avail.width() < 1400 or avail.height() < 900:
        w.showMaximized()                  # laptop screens: use all of it
    else:
        w.resize(1320, 860)
        w.show()
    sys.exit(app.exec())


if __name__ == "__main__":
    main()
