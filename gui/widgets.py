"""Small building blocks shared by both tabs."""

from PySide6.QtCore import Signal
from PySide6.QtWidgets import (QButtonGroup, QFrame, QGridLayout, QHBoxLayout,
                               QLabel, QPushButton, QVBoxLayout, QWidget)


def card(title=None, spacing=12, margins=(18, 16, 18, 18)):
    """A white rounded panel. Returns (frame, inner vertical layout).
    `margins` is one number or (left, top, right, bottom)."""
    frame = QFrame()
    frame.setObjectName("card")
    lay = QVBoxLayout(frame)
    if isinstance(margins, int):
        margins = (margins,) * 4
    lay.setContentsMargins(*margins)
    lay.setSpacing(spacing)
    if title:
        lay.addWidget(section_title(title))
    return frame, lay


def section_title(text):
    lbl = QLabel(text.upper())
    lbl.setObjectName("sectionTitle")
    return lbl


def label(text, name=None, wrap=False):
    lbl = QLabel(text)
    if name:
        lbl.setObjectName(name)
    lbl.setWordWrap(wrap)
    return lbl


def repolish(w):
    w.style().unpolish(w)
    w.style().polish(w)


class Metric(QWidget):
    """A caption above a monospace value. Shows a dash when unavailable."""

    def __init__(self, caption, tooltip=None, parent=None):
        super().__init__(parent)
        lay = QVBoxLayout(self)
        lay.setContentsMargins(0, 0, 0, 0)
        lay.setSpacing(2)
        self._caption = label(caption, "metricLabel")
        self._value = label("—", "metricValue")
        lay.addWidget(self._caption)
        lay.addWidget(self._value)
        if tooltip:
            self.setToolTip(tooltip)
        self.clear()

    def set(self, value):
        if value is None:
            self.clear()
            return
        self._value.setText(f"{value:,}" if isinstance(value, int) else str(value))
        self._value.setProperty("unavailable", False)
        repolish(self._value)

    def clear(self):
        self._value.setText("—")
        self._value.setProperty("unavailable", True)
        repolish(self._value)


class MetricGrid(QWidget):
    def __init__(self, metrics, columns=2, parent=None):
        super().__init__(parent)
        grid = QGridLayout(self)
        grid.setContentsMargins(0, 0, 0, 0)
        grid.setHorizontalSpacing(24)
        grid.setVerticalSpacing(16)
        for i, m in enumerate(metrics):
            grid.addWidget(m, i // columns, i % columns)
        for c in range(columns):
            grid.setColumnStretch(c, 1)


class Segmented(QWidget):
    """Two or more mutually exclusive buttons drawn as one control."""

    changed = Signal(int)

    def __init__(self, options, parent=None):
        super().__init__(parent)
        lay = QHBoxLayout(self)
        lay.setContentsMargins(0, 0, 0, 0)
        lay.setSpacing(0)
        self._group = QButtonGroup(self)
        self._group.setExclusive(True)
        for i, text in enumerate(options):
            b = QPushButton(text)
            b.setObjectName("segment")
            b.setCheckable(True)
            if i == 0:
                b.setProperty("pos", "left")
            elif i == len(options) - 1:
                b.setProperty("pos", "right")
            else:
                b.setProperty("pos", "middle")
            self._group.addButton(b, i)
            lay.addWidget(b)
        self._group.button(0).setChecked(True)
        self._group.idClicked.connect(self.changed)

    def index(self):
        return self._group.checkedId()

    def set_index(self, i):
        self._group.button(i).setChecked(True)
