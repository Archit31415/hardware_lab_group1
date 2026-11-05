"""Calculator tab: talks to apps/calc.c over the serial link.

calc.c replies to each input line with (see process() in calc.c):

    = 15
      int32 0x0000000f | 3 cycles | hw op: 1 cycle
      note: <RISC-V edge case>                       (optional)
      overflow: result does not fit in 32 bits       (optional)
    >

or "error: <message>", "mode: ...", "display: ...". An optional line

      perf: inst=12 br=1 mis=0 div=0 lu=0

carries the remaining performance counters for the same measured window;
the panel shows them when the firmware prints it.
"""

import re

from PySide6.QtCore import Qt, QTimer, Signal
from PySide6.QtGui import QKeySequence, QShortcut
from PySide6.QtWidgets import (QAbstractItemView, QGridLayout, QHBoxLayout,
                               QHeaderView, QLabel, QLineEdit, QPushButton,
                               QTableWidget, QTableWidgetItem, QVBoxLayout,
                               QWidget)

from widgets import Metric, MetricGrid, Segmented, card, label, repolish

REPLY_TIMEOUT_MS = 2000

RE_RESULT = re.compile(r"^= (.*)$")
RE_DETAIL = re.compile(r"^\s+(int32|fp32) 0x([0-9a-fA-F]{8}) \| (\d+) cycles?"
                       r"(?: \| hw op: (\d+) cycles?)?")
RE_PERF = re.compile(r"^\s+perf:\s*(.*)$")
RE_NOTE = re.compile(r"^\s+note: (.*)$")
RE_OVERFLOW = re.compile(r"^\s+overflow: (.*)$")
RE_ERROR = re.compile(r"^error: (.*)$")
RE_MODE = re.compile(r"^mode: (int|float)")

# keypad rows: (label, text to insert or action, style)
FN_ROWS = [
    [("sqrt", "sqrt "), ("sqr", "sqr "), ("abs", "abs "), ("inv", "inv "), ("gcd", "gcd ")],
    [("&&", " & "), ("|", " | "), ("^", " ^ "), ("~", "~"), ("x!", "!")],
    [("<<", " << "), (">>", " >> "), (">>>", " >>> "), ("mod", " % "), ("xʸ", " ** ")],
]
MAIN_ROWS = [
    [("7", "7", "key"), ("8", "8", "key"), ("9", "9", "key"), ("÷", " / ", "keyOp"), ("C", "@clear_input", "keyOp")],
    [("4", "4", "key"), ("5", "5", "key"), ("6", "6", "key"), ("×", " * ", "keyOp"), ("⌫", "@backspace", "keyOp")],
    [("1", "1", "key"), ("2", "2", "key"), ("3", "3", "key"), ("−", " - ", "keyOp"), ("ans", "ans", "keyOp")],
    [("0x", "0x", "key"), ("0", "0", "key"), (".", ".", "key"), ("+", " + ", "keyOp"), ("=", "@submit", "keyEquals")],
]


class CalcReply:
    def __init__(self, expr):
        self.expr = expr
        self.value = None
        self.kind = None          # "int32" / "fp32"
        self.bits = None
        self.cycles = None
        self.hw_cycles = None
        self.perf = {}
        self.notes = []
        self.overflow = None
        self.error = None
        self.got_any = False


class CalcTab(QWidget):
    status_message = Signal(str)

    def __init__(self, link, parent=None):
        super().__init__(parent)
        self.link = link
        self._reply = None
        self._recall = []          # submitted expressions, for Up/Down
        self._recall_pos = 0
        self._timeout = QTimer(self, singleShot=True, interval=REPLY_TIMEOUT_MS)
        self._timeout.timeout.connect(self._on_timeout)

        link.line_received.connect(self._on_line)
        link.prompt_received.connect(self._finish_reply)

        root = QHBoxLayout(self)
        root.setContentsMargins(16, 16, 16, 16)
        root.setSpacing(16)
        root.addWidget(self._build_input(), 5)
        root.addLayout(self._build_results(), 6)

    # -- layout -------------------------------------------------------------
    def _build_input(self):
        frame, lay = card()
        lay.setSpacing(14)

        top = QHBoxLayout()
        top.addWidget(label("Number format", "metricLabel"))
        top.addStretch()
        self.mode = Segmented(["Integer", "FP32"])
        self.mode.changed.connect(lambda i: self._send_command("float" if i else "int"))
        self.mode.setToolTip("Switches the board between 32-bit signed integer and IEEE-754 FP32")
        top.addWidget(self.mode)
        lay.addLayout(top)

        self.expr = QLineEdit()
        self.expr.setObjectName("expression")
        self.expr.setPlaceholderText("12 * 34")
        self.expr.setAlignment(Qt.AlignRight)
        self.expr.returnPressed.connect(self.submit)
        lay.addWidget(self.expr)

        self.preview = label("", "muted")
        self.preview.setAlignment(Qt.AlignRight)
        lay.addWidget(self.preview)

        fn = QGridLayout()
        fn.setSpacing(6)
        for r, row in enumerate(FN_ROWS):
            for c, (text, insert) in enumerate(row):
                fn.addWidget(self._key(text, insert, "keyFn"), r, c)
        lay.addLayout(fn)

        main = QGridLayout()
        main.setSpacing(6)
        for r, row in enumerate(MAIN_ROWS):
            for c, (text, insert, style) in enumerate(row):
                main.addWidget(self._key(text, insert, style), r, c)
        lay.addLayout(main)

        bottom = QHBoxLayout()
        reset = QPushButton("Reset ans")
        reset.setToolTip("Sends \"clear\": the board's last result (ans) becomes 0")
        reset.clicked.connect(lambda: self._send_command("clear"))
        bottom.addWidget(reset)
        bottom.addStretch()
        bottom.addWidget(label("7-segment", "metricLabel"))
        self.seg_view = Segmented(["Dec", "Hex"])
        self.seg_view.changed.connect(lambda i: self._send_command("hex" if i else "dec"))
        bottom.addWidget(self.seg_view)
        lay.addLayout(bottom)

        lay.addStretch()

        QShortcut(QKeySequence(Qt.Key_Escape), self, self.clear_input)
        for key, step in ((Qt.Key_Up, -1), (Qt.Key_Down, 1)):
            sc = QShortcut(QKeySequence(key), self.expr, lambda s=step: self._recall_step(s))
            sc.setContext(Qt.WidgetShortcut)
        return frame

    def _key(self, text, action, style):
        b = QPushButton(text)
        b.setObjectName(style)
        b.setFocusPolicy(Qt.NoFocus)
        if action.startswith("@"):
            b.clicked.connect(getattr(self, action[1:]))
        else:
            b.clicked.connect(lambda: self._insert(action))
        return b

    def _build_results(self):
        col = QVBoxLayout()
        col.setSpacing(14)

        res, lay = card("Result", spacing=6)
        self.value = label("0", "bigValue")
        self.value.setTextInteractionFlags(Qt.TextSelectableByMouse)
        self.bits = label("int32 0x00000000", "hexValue")
        self.bits.setTextInteractionFlags(Qt.TextSelectableByMouse)
        lay.addWidget(self.value)
        lay.addWidget(self.bits)
        self.flags = QVBoxLayout()
        self.flags.setSpacing(6)
        lay.addLayout(self.flags)
        col.addWidget(res)

        ex, lay = card("Execution on the RV32IMF core")
        self.m_cycles = Metric("Cycles", "Measured cycles of the operation (counter-read overhead subtracted)")
        self.m_hw = Metric("HW op latency", "Cycles of the single hardware instruction (MUL, DIV, FDIV.S, ...)")
        self.m_inst = Metric("Instructions")
        self.m_cpi = Metric("CPI", "Cycles per instruction")
        lay.addWidget(MetricGrid([self.m_cycles, self.m_hw, self.m_inst, self.m_cpi], columns=4))
        col.addWidget(ex)

        hist, lay = card("History", spacing=8)
        self.history = QTableWidget(0, 3)
        self.history.setHorizontalHeaderLabels(["Expression", "Result", "Cycles"])
        self.history.verticalHeader().hide()
        self.history.setShowGrid(False)
        self.history.setEditTriggers(QAbstractItemView.NoEditTriggers)
        self.history.setSelectionBehavior(QAbstractItemView.SelectRows)
        self.history.setFocusPolicy(Qt.NoFocus)
        h = self.history.horizontalHeader()
        h.setSectionResizeMode(0, QHeaderView.Stretch)
        h.setSectionResizeMode(1, QHeaderView.Stretch)
        h.setSectionResizeMode(2, QHeaderView.ResizeToContents)
        h.setDefaultAlignment(Qt.AlignLeft)
        self.history.cellDoubleClicked.connect(self._reuse_history)
        self.history.setToolTip("Double-click a row to edit it again")
        lay.addWidget(self.history)
        col.addWidget(hist, 1)
        return col

    def reset_session(self):
        """The board restarts in integer mode with ans = 0 when reprogrammed."""
        self._timeout.stop()
        self._reply = None
        self.mode.set_index(0)
        self.seg_view.set_index(0)

    # -- input --------------------------------------------------------------
    def _insert(self, text):
        if text.startswith(" ") and not self.expr.text().strip():
            text = text.lstrip()            # leading operator: chain on ans
        self.expr.insert(text)
        self.expr.setFocus()

    def clear_input(self):
        self.expr.clear()
        self.expr.setFocus()

    def backspace(self):
        self.expr.backspace()
        self.expr.setFocus()

    def _recall_step(self, d):
        if not self._recall:
            return
        self._recall_pos = max(0, min(len(self._recall), self._recall_pos + d))
        self.expr.setText(self._recall[self._recall_pos] if self._recall_pos < len(self._recall) else "")

    def _reuse_history(self, row, _col):
        self.expr.setText(self.history.item(row, 0).text())
        self.expr.setFocus()

    def submit(self):
        text = " ".join(self.expr.text().split())
        if not text:
            return
        if not self.link.is_open():
            self.status_message.emit("Not connected: choose the board's COM port and press Connect.")
            return
        self._recall.append(text)
        self._recall_pos = len(self._recall)
        self._start_reply(text)
        self.link.send_line(text)
        self.preview.setText(text)
        self.expr.clear()

    def _send_command(self, cmd):
        if self.link.is_open():
            self._start_reply(None)
            self.link.send_line(cmd)

    # -- reply parsing ------------------------------------------------------
    def _start_reply(self, expr):
        self._reply = CalcReply(expr)
        self._timeout.start()

    def _on_line(self, line):
        r = self._reply
        if r is None or line.startswith(">"):
            return
        m = RE_MODE.match(line)
        if m:
            self.mode.set_index(1 if m.group(1) == "float" else 0)
            r.got_any = True
            return
        if line.startswith("display: "):
            self.seg_view.set_index(1 if "hex" in line else 0)
            r.got_any = True
            return
        if r.expr is None:
            r.got_any = True
            return
        for regex, handler in ((RE_RESULT, self._set_value), (RE_DETAIL, self._set_detail),
                               (RE_PERF, self._set_perf), (RE_NOTE, self._add_note),
                               (RE_OVERFLOW, self._set_overflow), (RE_ERROR, self._set_error)):
            m = regex.match(line)
            if m:
                handler(r, m)
                r.got_any = True
                return

    @staticmethod
    def _set_value(r, m):
        r.value = m.group(1).strip()

    @staticmethod
    def _set_detail(r, m):
        r.kind, r.bits, r.cycles = m.group(1), m.group(2).lower(), int(m.group(3))
        r.hw_cycles = int(m.group(4)) if m.group(4) else None

    @staticmethod
    def _set_perf(r, m):
        for key, val in re.findall(r"(\w+)=(\d+)", m.group(1)):
            r.perf[key] = int(val)

    @staticmethod
    def _add_note(r, m):
        r.notes.append(m.group(1))

    @staticmethod
    def _set_overflow(r, m):
        r.overflow = m.group(1)

    @staticmethod
    def _set_error(r, m):
        r.error = m.group(1)

    def _finish_reply(self):
        r, self._reply = self._reply, None
        self._timeout.stop()
        if r is None or r.expr is None or not r.got_any:
            return
        self._show(r)

    def _on_timeout(self):
        r = self._reply
        if r is not None and r.got_any:
            self._finish_reply()
            return
        self._reply = None
        self.status_message.emit("No reply from the board. Is the calculator firmware (calc) loaded?")

    # -- display ------------------------------------------------------------
    def _show(self, r):
        while self.flags.count():
            w = self.flags.takeAt(0).widget()
            w.setParent(None)
            w.deleteLater()

        if r.error:
            self.value.setText("Error")
            self.bits.setText(r.error)
            self._add_flag(r.error, "error")
            self._add_history(r.expr, "error", "")
            for m in (self.m_cycles, self.m_hw, self.m_inst, self.m_cpi):
                m.clear()
            return

        self.value.setText(r.value or "")
        self.bits.setText(f"{r.kind} 0x{r.bits}" if r.bits else "")
        for note in r.notes:
            self._add_flag(note, "warn")
        if r.overflow:
            self._add_flag("Overflow: " + r.overflow, "warn")

        self.m_cycles.set(r.cycles)
        self.m_hw.set(r.hw_cycles)
        p = r.perf
        self.m_inst.set(p.get("inst"))
        self.m_cpi.set(f"{r.cycles / p['inst']:.2f}" if p.get("inst") and r.cycles is not None else None)

        self._add_history(r.expr, r.value or "", "" if r.cycles is None else f"{r.cycles:,}")

    def _add_flag(self, text, level):
        f = QLabel(text)
        f.setObjectName("flag")
        f.setProperty("level", level)
        f.setWordWrap(True)
        repolish(f)
        self.flags.addWidget(f)

    def _add_history(self, expr, result, cycles):
        self.history.insertRow(0)
        for c, text in enumerate((expr, result, cycles)):
            item = QTableWidgetItem(text)
            if c == 2:
                item.setTextAlignment(Qt.AlignRight | Qt.AlignVCenter)
            self.history.setItem(0, c, item)
