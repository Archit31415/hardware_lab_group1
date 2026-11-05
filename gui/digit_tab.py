"""Digit recognition tab: draw on a 560x560 canvas, preprocess, classify on
the board (apps/nn_demo.c) and show the prediction with its cycle cost."""

from PIL import Image, ImageOps
from PySide6.QtCore import QPointF, QRectF, QSettings, Qt, QTimer, Signal
from PySide6.QtGui import QColor, QImage, QPainter, QPen
from PySide6.QtWidgets import (QCheckBox, QHBoxLayout, QPushButton, QSlider,
                               QVBoxLayout, QWidget)

import style
from preprocess import FORMATS
from serial_link import MODE_HW, MODE_SW
from widgets import Metric, MetricGrid, Segmented, card, label

CANVAS_SIZE = 560
CPU_HZ = 25_000_000          # CPU clock on the board (fpga/rtl/nexys_a7_top.v)
REPLY_TIMEOUT_MS = 3000
FORMAT_KEYS = ["mnist28", "optdigits8"]
FORMAT_NOTES = {
    "mnist28": "20 × 20 digit, 4 px border, centred.",
    "optdigits8": "optdigits: 4 × 4 block counts.",
}
FORMAT_TOOLTIP = ("Preview only: the board always receives the 8 × 8 input, which is all the\n"
                  "current nn_demo model accepts. 28 × 28 needs firmware with a 28 × 28 model.")


class DrawCanvas(QWidget):
    """Fixed-size drawing surface. Strokes are dark on white; ink() returns
    the inverse (255 = ink) as a Pillow "L" image."""

    stroke_finished = Signal()
    changed = Signal()

    def __init__(self, parent=None):
        super().__init__(parent)
        self.setFixedSize(CANVAS_SIZE, CANVAS_SIZE)
        self.setCursor(Qt.CrossCursor)
        self.brush = 36
        self._img = QImage(CANVAS_SIZE, CANVAS_SIZE, QImage.Format_Grayscale8)
        self._undo = []
        self._last = None
        self._empty = True
        self.clear()

    def clear(self):
        self._img.fill(255)
        self._undo.clear()
        self._empty = True
        self.update()
        self.changed.emit()

    def undo(self):
        if self._undo:
            self._img, self._empty = self._undo.pop()
            self.update()
            self.changed.emit()

    def is_empty(self):
        return self._empty

    def ink(self):
        img = Image.frombuffer("L", (CANVAS_SIZE, CANVAS_SIZE), bytes(self._img.constBits()),
                               "raw", "L", self._img.bytesPerLine(), 1)
        return ImageOps.invert(img)

    def _draw_to(self, p):
        painter = QPainter(self._img)
        painter.setRenderHint(QPainter.Antialiasing)
        painter.setPen(QPen(QColor(0, 0, 0), self.brush, Qt.SolidLine, Qt.RoundCap, Qt.RoundJoin))
        if self._last is None:
            painter.drawPoint(p)
        else:
            painter.drawLine(self._last, p)
        painter.end()
        self._last = p
        self._empty = False
        self.update()

    def mousePressEvent(self, e):
        if e.button() == Qt.LeftButton:
            self._undo.append((self._img.copy(), self._empty))
            del self._undo[:-30]
            self._last = None
            self._draw_to(QPointF(e.position()))

    def mouseMoveEvent(self, e):
        if e.buttons() & Qt.LeftButton:
            self._draw_to(QPointF(e.position()))

    def mouseReleaseEvent(self, e):
        if e.button() == Qt.LeftButton and self._last is not None:
            self._last = None
            self.changed.emit()
            self.stroke_finished.emit()

    def paintEvent(self, _e):
        p = QPainter(self)
        p.drawImage(0, 0, self._img)
        p.setPen(QColor(style.BORDER))
        p.drawRect(QRectF(0.5, 0.5, CANVAS_SIZE - 1, CANVAS_SIZE - 1))
        if self._empty:
            p.setPen(QColor(style.BORDER_STRONG))
            p.drawText(self.rect(), Qt.AlignCenter, "Draw a digit")


class PixelPreview(QWidget):
    """Shows the model input enlarged with nearest-neighbour cells."""

    def __init__(self, size=196, parent=None):
        super().__init__(parent)
        self.setFixedSize(size, size)
        self._px = Image.new("L", (28, 28), 0)

    def set_pixels(self, px):
        self._px = px
        self.update()

    def paintEvent(self, _e):
        p = QPainter(self)
        n = self._px.width
        data = self._px.tobytes()
        cell = self.width() / n
        for y in range(n):
            for x in range(n):
                v = 255 - data[y * n + x]
                p.fillRect(int(x * cell), int(y * cell),
                           int((x + 1) * cell) - int(x * cell),
                           int((y + 1) * cell) - int(y * cell), QColor(v, v, v))
        if n <= 28:
            p.setPen(QColor(0, 0, 0, 14))
            for i in range(1, n):
                o = int(i * cell)
                p.drawLine(o, 0, o, self.height())
                p.drawLine(0, o, self.width(), o)
        p.setPen(QColor(style.BORDER))
        p.drawRect(QRectF(0.5, 0.5, self.width() - 1, self.height() - 1))


class DigitTab(QWidget):
    status_message = Signal(str)

    def __init__(self, link, parent=None):
        super().__init__(parent)
        self.link = link
        self.settings = QSettings()
        self._queue = []           # modes still to send for the current request
        self._waiting = None       # mode of the frame in flight
        self._results = {}         # mode -> result for the current drawing
        self._timeout = QTimer(self, singleShot=True, interval=REPLY_TIMEOUT_MS)
        self._timeout.timeout.connect(self._on_timeout)
        self._pixels = None
        link.result_received.connect(self._on_result)

        root = QHBoxLayout(self)
        root.setContentsMargins(16, 16, 16, 16)
        root.setSpacing(16)
        root.addWidget(self._build_canvas(), 0, Qt.AlignTop)
        root.addLayout(self._build_side(), 1)

        self._update_preview()
        self._reset_comparison()

    # -- layout -------------------------------------------------------------
    def _build_canvas(self):
        frame, lay = card(margins=12)
        self.canvas = DrawCanvas()
        self.canvas.changed.connect(self._on_drawing_changed)
        self.canvas.stroke_finished.connect(self._on_stroke)
        lay.addWidget(self.canvas)
        return frame

    def _build_side(self):
        col = QVBoxLayout()
        col.setSpacing(14)

        tools, lay = card(margins=(16, 10, 16, 10))
        row = QHBoxLayout()
        row.setSpacing(8)
        clear = QPushButton("Clear")
        clear.setShortcut("Delete")
        clear.clicked.connect(self.canvas.clear)
        undo = QPushButton("Undo")
        undo.setShortcut("Ctrl+Z")
        undo.clicked.connect(self.canvas.undo)
        row.addWidget(clear)
        row.addWidget(undo)
        row.addSpacing(14)
        row.addWidget(label("Brush", "metricLabel"))
        brush = QSlider(Qt.Horizontal)
        brush.setRange(16, 64)
        brush.setValue(self.canvas.brush)
        brush.setFixedWidth(110)
        brush.valueChanged.connect(lambda v: setattr(self.canvas, "brush", v))
        row.addWidget(brush)
        row.addStretch()
        self.auto = QCheckBox("Classify after each stroke")
        self.auto.setChecked(self.settings.value("digit/auto", True, bool))
        self.auto.toggled.connect(lambda v: self.settings.setValue("digit/auto", v))
        row.addWidget(self.auto)
        lay.addLayout(row)
        col.addWidget(tools)

        top = QHBoxLayout()
        top.setSpacing(14)
        inp, lay = card("Model input", spacing=10)
        self.fmt = Segmented(["28 × 28", "8 × 8"])
        self.fmt.set_index(int(self.settings.value("digit/format", 1)))
        self.fmt.changed.connect(self._on_format)
        self.fmt.setToolTip(FORMAT_TOOLTIP)
        lay.addWidget(self.fmt, 0, Qt.AlignLeft)
        self.preview = PixelPreview(140)
        lay.addWidget(self.preview)
        self.fmt_note = label("", "muted", wrap=True)
        self.fmt_note.setStyleSheet("font-size: 8.5pt;")
        lay.addWidget(self.fmt_note)
        top.addWidget(inp)

        pred, lay = card("Prediction", spacing=4)
        self.digit = label("—")
        self.digit.setStyleSheet(f"font-family: {style.MONO}; font-size: 60pt; font-weight: 300;")
        lay.addWidget(self.digit)
        self.conf = label("", "muted")
        self.engine_used = label("", "muted")
        lay.addWidget(self.conf)
        lay.addWidget(self.engine_used)
        lay.addStretch()
        top.addWidget(pred, 1)
        col.addLayout(top)

        run, lay = card("Inference")
        mode_row = QHBoxLayout()
        self.engine = Segmented(["HW MAC", "CPU"])
        self.engine.setToolTip("HW MAC: dot products on the MAC accelerator. CPU: plain RV32IM loop.")
        mode_row.addWidget(self.engine)
        mode_row.addStretch()
        self.compare_btn = QPushButton("Run both")
        self.compare_btn.setToolTip("Classify on the CPU, then on the MAC accelerator, and compare cycles")
        self.compare_btn.clicked.connect(lambda: self.classify([MODE_SW, MODE_HW]))
        mode_row.addWidget(self.compare_btn)
        self.classify_btn = QPushButton("Classify")
        self.classify_btn.setObjectName("primary")
        self.classify_btn.clicked.connect(lambda: self.classify([self._engine_mode()]))
        mode_row.addWidget(self.classify_btn)
        lay.addLayout(mode_row)

        self.m_cyc = Metric("Cycles", "Total inference cycles reported by the board")
        self.m_time = Metric("Time at 25 MHz")
        self.m_mac = Metric("MAC busy cycles", "Cycles spent inside MAC accelerator dot products")
        self.m_inst = Metric("Instructions", "Reported by the board in CPU mode only")
        lay.addWidget(MetricGrid([self.m_cyc, self.m_time, self.m_mac, self.m_inst], columns=4))
        self.cmp_text = label("", "muted", wrap=True)
        self.cmp_text.setStyleSheet("font-size: 9pt;")
        lay.addWidget(self.cmp_text)
        col.addWidget(run)

        col.addStretch()
        return col

    def reset_session(self):
        """Forget any request in flight: the board is being reprogrammed."""
        self._timeout.stop()
        self._queue.clear()
        self._waiting = None
        self._set_busy(False)

    # -- state --------------------------------------------------------------
    def _format_key(self):
        return FORMAT_KEYS[self.fmt.index()]

    def _engine_mode(self):
        return MODE_HW if self.engine.index() == 0 else MODE_SW

    def _model_input(self):
        return FORMATS[self._format_key()](self.canvas.ink())

    def _update_preview(self):
        self.preview.set_pixels(self._model_input())
        self.fmt_note.setText(FORMAT_NOTES[self._format_key()])

    def _on_format(self, i):
        self.settings.setValue("digit/format", i)
        self._results.clear()
        self._update_preview()

    def _on_drawing_changed(self):
        self._results.clear()
        self._reset_comparison()
        self._update_preview()
        if self.canvas.is_empty():
            self._reset_result()

    def _on_stroke(self):
        if self.auto.isChecked() and self.link.is_open() and self._waiting is None:
            self.classify([self._engine_mode()])

    # -- classification -----------------------------------------------------
    def classify(self, modes):
        if self.canvas.is_empty():
            self.status_message.emit("Draw a digit first.")
            return
        if not self.link.is_open():
            self.status_message.emit("Not connected: choose the board's COM port and press Connect.")
            return
        if self._waiting is not None:
            return
        self._pixels = FORMATS["optdigits8"](self.canvas.ink())   # all nn_demo accepts
        self._queue = list(modes)
        self._send_next()

    def _send_next(self):
        if not self._queue:
            self._waiting = None
            self._set_busy(False)
            return
        self._waiting = self._queue.pop(0)
        self._set_busy(True)
        self.link.send_frame(self._pixels, self._waiting)
        self._timeout.start()

    def _set_busy(self, busy):
        self.classify_btn.setEnabled(not busy)
        self.compare_btn.setEnabled(not busy)

    def _on_result(self, res):
        if self._waiting is None:
            return
        self._timeout.stop()
        mode = self._waiting
        self._results[mode] = res
        self._show_result(res, mode)
        self._show_comparison()
        self._send_next()

    def _on_timeout(self):
        self._queue.clear()
        self._waiting = None
        self._set_busy(False)
        self.status_message.emit("No reply from the board. Is the digit firmware (nn_demo) loaded, "
                                 "and does it accept this input format?")

    # -- display ------------------------------------------------------------
    def _reset_result(self):
        self.digit.setText("—")
        self.conf.setText("")
        self.engine_used.setText("")
        for m in (self.m_cyc, self.m_time, self.m_mac, self.m_inst):
            m.clear()

    def _reset_comparison(self):
        self.cmp_text.setText("“Run both” compares the CPU and the MAC accelerator on this drawing.")
        self.cmp_text.setStyleSheet("font-size: 9pt;")

    def _show_result(self, res, mode):
        self.digit.setText(str(res["digit"]))
        self.conf.setText(f"Confidence {res['confidence']} %")
        self.engine_used.setText("on the MAC accelerator" if mode == MODE_HW else "on the CPU (software loop)")
        cyc = res["cycles"]
        self.m_cyc.set(cyc)
        self.m_time.set(f"{cyc / CPU_HZ * 1e6:,.1f} µs")
        self.m_mac.set(res["mac_cycles"] if mode == MODE_HW else None)
        # nn_demo.c reports inst = cycles in HW mode (no real count), so hide it
        self.m_inst.set(res["instructions"] if mode == MODE_SW else None)

    def _show_comparison(self):
        sw, hw = self._results.get(MODE_SW), self._results.get(MODE_HW)
        if not (sw and hw):
            return
        text = f"CPU {sw['cycles']:,} cycles  ·  MAC {hw['cycles']:,} cycles"
        if hw["cycles"]:
            text += f"  ·  accelerator {sw['cycles'] / hw['cycles']:.2f}× faster"
        if sw["digit"] != hw["digit"]:
            text += f"\nThe engines disagree (CPU {sw['digit']}, MAC {hw['digit']}); they should match."
        self.cmp_text.setText(text)
        self.cmp_text.setStyleSheet(f"font-size: 9pt; color: {style.TEXT};")
