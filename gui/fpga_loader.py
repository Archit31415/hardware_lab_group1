"""Loads a saved bitstream onto the board over USB-JTAG with xsdb.

xsdb is far lighter than Vivado, and with a hw_server already listening a query
takes under 3 s. A hw_server that xsdb launches itself dies with it, so the
loader keeps its own running: only the first load of a session pays its start-up.

Bitstreams are the fpga/out/<firmware>.bit files from `make bit-<firmware>`,
found by walking up from this file (or the exe), so the app has to stay inside
the repository; put a shortcut on the Desktop rather than moving the exe.
"""

import glob
import os
import shutil
import socket
import subprocess
import sys
import tempfile
from pathlib import Path

from PySide6.QtCore import QObject, QProcess, QTimer, Signal

PROGRAM_TIMEOUT_MS = 60_000
HW_SERVER_PORT = 3121

PROGRAM_TCL = """\
if {{[catch {{
    connect
    targets -set -filter {{name =~ "xc7a100t*"}}
    fpga -file {{{bit}}}
}} err]}} {{
    puts "RV32_FAIL: $err"
    exit 1
}}
puts RV32_OK
catch disconnect
exit
"""


def find_xsdb():
    found = shutil.which("xsdb.bat") or shutil.which("xsdb")
    if found:
        return found
    for pattern in (r"C:\AMDDesignTools\*\Vivado\bin\xsdb.bat",
                    r"C:\Xilinx\Vivado\*\bin\xsdb.bat",
                    r"C:\Xilinx\*\Vivado\bin\xsdb.bat"):
        hits = sorted(glob.glob(pattern), reverse=True)     # newest version first
        if hits:
            return hits[0]
    return None


def find_bitstream(firmware):
    base = Path(sys.executable if getattr(sys, "frozen", False) else __file__).resolve().parent
    for root in (base, *base.parents):
        bit = root / "fpga" / "out" / f"{firmware}.bit"
        if bit.exists():
            return bit
    return None


def hw_server_listening():
    with socket.socket() as s:
        s.settimeout(0.1)
        return s.connect_ex(("127.0.0.1", HW_SERVER_PORT)) == 0


class FpgaLoader(QObject):
    """program(firmware) runs in the background and emits finished(firmware,
    ok, message). Only one load runs at a time."""

    finished = Signal(str, bool, str)

    def __init__(self, parent=None):
        super().__init__(parent)
        self._firmware = None
        self._output = ""
        self._proc = QProcess(self)
        self._proc.setProcessChannelMode(QProcess.MergedChannels)
        self._proc.readyRead.connect(self._on_output)
        self._proc.finished.connect(self._on_finished)
        self._proc.errorOccurred.connect(self._on_error)
        self._timeout = QTimer(self, singleShot=True, interval=PROGRAM_TIMEOUT_MS)
        self._timeout.timeout.connect(self._on_timeout)
        self._server_started = False
        self._server_wait = QTimer(self, interval=200)
        self._server_wait.timeout.connect(self._poll_server)
        self._xsdb_args = []

    def is_busy(self):
        return self._firmware is not None

    def program(self, firmware):
        xsdb = find_xsdb()
        bit = find_bitstream(firmware)
        if xsdb is None:
            self._fail_later(firmware, "xsdb not found. Is Vivado installed?")
            return
        if bit is None:
            self._fail_later(firmware, f"fpga/out/{firmware}.bit not found. "
                                       f"Build it with: make bit-{firmware}")
            return

        script = os.path.join(tempfile.gettempdir(), "rv32_console_program.tcl")
        with open(script, "w", encoding="utf-8") as f:
            f.write(PROGRAM_TCL.format(bit=bit.as_posix()))

        self._firmware = firmware
        self._output = ""
        self._timeout.start()
        self._xsdb_args = ["/c", xsdb, script]
        if hw_server_listening():
            self._run_xsdb()
            return
        if not self._server_started:
            # Detached: it outlives the app, so closing never waits on it and
            # the next launch finds it already running
            self._server_started = True
            subprocess.Popen(["cmd.exe", "/c", str(Path(xsdb).with_name("hw_server.bat"))],
                             stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL, close_fds=True,
                             creationflags=subprocess.CREATE_NO_WINDOW)
        self._server_wait.start()

    def _poll_server(self):
        if hw_server_listening():
            self._server_wait.stop()
            self._run_xsdb()

    def _run_xsdb(self):
        self._proc.start("cmd.exe", self._xsdb_args)

    def _fail_later(self, firmware, message):
        QTimer.singleShot(0, lambda: self.finished.emit(firmware, False, message))

    def _done(self, ok, message):
        firmware, self._firmware = self._firmware, None
        self._timeout.stop()
        if firmware is not None:
            self.finished.emit(firmware, ok, message)

    def _on_output(self):
        self._output += bytes(self._proc.readAll()).decode("utf-8", errors="replace")

    def _on_finished(self):
        self._on_output()
        if "RV32_OK" in self._output:
            self._done(True, "")
            return
        for line in self._output.splitlines():
            if line.startswith("RV32_FAIL:"):
                reason = line.split(":", 1)[1].strip()
                if "no targets" in reason.lower():
                    reason = "FPGA not found. Is the board plugged in and switched on?"
                self._done(False, reason)
                return
        self._done(False, "xsdb stopped without programming the board.")

    def _on_error(self, error):
        if error == QProcess.FailedToStart:
            self._done(False, "Could not start xsdb.")

    def _on_timeout(self):
        self._server_wait.stop()
        self._proc.kill()
        self._done(False, "Programming timed out.")
