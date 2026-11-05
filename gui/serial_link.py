"""USB-UART link to the Nexys A7 (115200 8N1).

The board runs one firmware at a time and both speak over the same port:

* apps/calc.c    - plain ASCII text. The PC sends a line ending in '\\n'; the
                   board echoes it, prints result lines, then the prompt "> ".
* apps/nn_demo.c - binary frames. The PC sends 0x55, mode, 64 pixels; the
                   board answers with a 20-byte packet starting with 0xAA
                   (XOR checksum in the last byte). Its banner and self-test
                   output are ASCII text.

The calculator never prints bytes >= 0x80, so 0xAA unambiguously starts a
result packet; everything else is treated as text.
"""

import struct

from PySide6.QtCore import QObject, QTimer, Signal
from PySide6.QtSerialPort import QSerialPort, QSerialPortInfo

BAUD = 115200

FRAME_8X8 = 0x55       # nn_demo.c: 0x55, mode, 64 pixels
FRAME_28X28 = 0x56     # 28x28 firmware: 0x56, mode, 784 pixels
RESULT_HEADER = 0xAA
RESULT_LEN = 20

MODE_SW = 0
MODE_HW = 1


def available_ports():
    """[(port name, description)] for every serial port, FTDI (Digilent) first."""
    ports = []
    for info in QSerialPortInfo.availablePorts():
        desc = info.description() or info.manufacturer() or ""
        ports.append((info.portName(), desc))
    ports.sort(key=lambda p: ("ftdi" not in p[1].lower() and "usb serial" not in p[1].lower(), p[0]))
    return ports


def parse_result_packet(pkt):
    """Decode a 20-byte nn_demo result packet, or None if the checksum fails."""
    csum = 0
    for b in pkt[:19]:
        csum ^= b
    if csum != pkt[19]:
        return None
    cyc, inst, mac_cyc = struct.unpack_from("<III", pkt, 3)
    return {
        "digit": pkt[1],
        "confidence": pkt[2],
        "cycles": cyc,
        "instructions": inst,
        "mac_cycles": mac_cyc,
    }


class StreamDemux:
    """Splits the incoming byte stream into text lines, prompts and packets.

    Feed bytes with feed(); it returns a list of events:
      ("text", str)    raw text as received, for a console view
      ("line", str)    a complete text line (without the newline)
      ("prompt", None) the calculator printed "> " and is waiting for input
      ("result", dict) a valid nn_demo result packet
    """

    def __init__(self):
        self._pending = bytearray()   # bytes not yet classified
        self._text = ""                # current, incomplete text line

    def feed(self, data):
        self._pending += data
        events = []
        while self._pending:
            if self._pending[0] == RESULT_HEADER:
                if len(self._pending) < RESULT_LEN:
                    break
                result = parse_result_packet(bytes(self._pending[:RESULT_LEN]))
                if result is None:
                    del self._pending[0]          # stray byte, resynchronise
                    continue
                del self._pending[:RESULT_LEN]
                events.append(("result", result))
                continue

            end = self._pending.find(bytes([RESULT_HEADER]))
            chunk = self._pending if end < 0 else self._pending[:end]
            self._consume_text(chunk.decode("ascii", errors="replace"), events)
            del self._pending[:len(chunk)]
        return events

    def _consume_text(self, s, events):
        events.append(("text", s))
        for ch in s:
            if ch == "\n":
                events.append(("line", self._text.rstrip("\r")))
                self._text = ""
            elif ch == "\b":
                self._text = self._text[:-1]
            elif ch != "\r":
                self._text += ch
        if self._text == "> ":
            events.append(("prompt", None))

    def reset(self):
        self._pending.clear()
        self._text = ""


class SerialLink(QObject):
    """Owns the serial port and turns its byte stream into Qt signals."""

    connected_changed = Signal(bool, str)   # is_open, port name or error text
    line_received = Signal(str)
    prompt_received = Signal()
    result_received = Signal(dict)
    raw_received = Signal(str)              # decoded text, for the console
    raw_sent = Signal(str)

    def __init__(self, parent=None):
        super().__init__(parent)
        self._port = QSerialPort(self)
        self._port.readyRead.connect(self._on_ready_read)
        self._port.errorOccurred.connect(self._on_error)
        self._demux = StreamDemux()

    # -- connection ---------------------------------------------------------
    def is_open(self):
        return self._port.isOpen()

    def open(self, name):
        self.close()
        self._port.setPortName(name)
        self._port.setBaudRate(BAUD)
        self._port.setDataBits(QSerialPort.Data8)
        self._port.setParity(QSerialPort.NoParity)
        self._port.setStopBits(QSerialPort.OneStop)
        self._port.setFlowControl(QSerialPort.NoFlowControl)
        self._demux.reset()
        if not self._port.open(QSerialPort.ReadWrite):
            self.connected_changed.emit(False, self._port.errorString())
            return False
        self.connected_changed.emit(True, name)
        return True

    def close(self, reason=""):
        if self._port.isOpen():
            self._port.close()
            self.connected_changed.emit(False, reason)

    def reset_stream(self):
        """Forget partial input, e.g. before the board is reprogrammed."""
        self._demux.reset()

    # -- sending ------------------------------------------------------------
    def send_line(self, text):
        self._write((text + "\n").encode("ascii", errors="replace"))
        self.raw_sent.emit(text)

    def send_frame(self, pixels, mode):
        """Send a classifier frame. `pixels` is an 8x8 or 28x28 Pillow "L" image."""
        side = pixels.width
        header = FRAME_8X8 if side == 8 else FRAME_28X28
        self._write(bytes([header, mode]) + pixels.tobytes())
        self.raw_sent.emit(f"[frame {side}x{side}, {'HW MAC' if mode else 'CPU'} mode, "
                           f"{side * side + 2} bytes]")

    def _write(self, data):
        if self._port.isOpen():
            self._port.write(data)

    # -- receiving ----------------------------------------------------------
    def feed(self, data):
        """Process received bytes (also used to replay data in tests)."""
        for kind, value in self._demux.feed(data):
            if kind == "text":
                self.raw_received.emit(value)
            elif kind == "line":
                self.line_received.emit(value)
            elif kind == "prompt":
                self.prompt_received.emit()
            else:
                self.result_received.emit(value)

    def _on_ready_read(self):
        self.feed(bytes(self._port.readAll()))

    def _on_error(self, error):
        if error == QSerialPort.ResourceError:   # cable unplugged / board off
            msg = self._port.errorString()
            QTimer.singleShot(0, lambda: self.close(msg))
