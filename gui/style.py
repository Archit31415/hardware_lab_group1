"""Colours and the application stylesheet: one neutral palette, one accent."""

BG = "#f7f7f5"
SURFACE = "#ffffff"
BORDER = "#e3e3e0"
BORDER_STRONG = "#c9c9c5"
TEXT = "#1c1c1a"
MUTED = "#76766f"
SUBTLE = "#efefec"
ACCENT = "#2f5bd3"
ACCENT_HOVER = "#2850bd"
OK = "#2f8a4e"
WARN = "#b26a00"
ERROR = "#c23b32"

MONO = "'Cascadia Mono', 'Consolas', monospace"

STYLESHEET = f"""
* {{
    font-family: 'Segoe UI', sans-serif;
    font-size: 10pt;
    color: {TEXT};
}}
QMainWindow, QWidget#root {{
    background: {BG};
}}

/* Top bar ---------------------------------------------------------------- */
QWidget#topbar {{
    background: {SURFACE};
    border-bottom: 1px solid {BORDER};
}}
QLabel#appTitle {{
    font-size: 11pt;
    font-weight: 600;
}}
QPushButton#tab {{
    background: transparent;
    border: none;
    border-bottom: 2px solid transparent;
    border-radius: 0;
    padding: 14px 12px 12px 12px;
    color: {MUTED};
    font-weight: 500;
}}
QPushButton#tab:hover {{
    color: {TEXT};
}}
QPushButton#tab:checked {{
    color: {TEXT};
    border-bottom: 2px solid {TEXT};
}}
QLabel#statusDot {{
    font-size: 9pt;
}}

QWidget#fpgaBanner[level="info"] {{
    background: {SUBTLE};
    border-bottom: 1px solid {BORDER};
}}
QWidget#fpgaBanner[level="error"] {{
    background: #f9e4e2;
    border-bottom: 1px solid {BORDER};
}}

/* Cards ------------------------------------------------------------------ */
QFrame#card {{
    background: {SURFACE};
    border: 1px solid {BORDER};
    border-radius: 8px;
}}
QLabel#sectionTitle {{
    color: {MUTED};
    font-size: 8.5pt;
    font-weight: 600;
    letter-spacing: 0.5px;
}}
QLabel#muted {{
    color: {MUTED};
}}
QLabel#metricLabel {{
    color: {MUTED};
    font-size: 9pt;
}}
QLabel#metricValue {{
    font-family: {MONO};
    font-size: 13pt;
}}
QLabel#metricValue[unavailable="true"] {{
    color: {BORDER_STRONG};
}}
QLabel#bigValue {{
    font-family: {MONO};
    font-size: 26pt;
}}
QLabel#hexValue {{
    font-family: {MONO};
    color: {MUTED};
}}
QLabel#flag {{
    border-radius: 4px;
    padding: 2px 8px;
    font-size: 9pt;
}}
QLabel#flag[level="warn"] {{
    background: #fbf1df;
    color: {WARN};
}}
QLabel#flag[level="error"] {{
    background: #f9e4e2;
    color: {ERROR};
}}

/* Inputs ----------------------------------------------------------------- */
QLineEdit, QComboBox {{
    background: {SURFACE};
    border: 1px solid {BORDER};
    border-radius: 6px;
    padding: 5px 8px;
    selection-background-color: {ACCENT};
}}
QLineEdit:focus, QComboBox:focus {{
    border-color: {ACCENT};
}}
QLineEdit#expression {{
    font-family: {MONO};
    font-size: 15pt;
    padding: 10px 12px;
}}
QComboBox::drop-down {{
    border: none;
    width: 20px;
}}
QComboBox QAbstractItemView {{
    background: {SURFACE};
    border: 1px solid {BORDER};
    selection-background-color: {SUBTLE};
    selection-color: {TEXT};
    outline: none;
}}

/* Buttons ---------------------------------------------------------------- */
QPushButton {{
    background: {SURFACE};
    border: 1px solid {BORDER};
    border-radius: 6px;
    padding: 6px 14px;
}}
QPushButton:hover {{
    background: {SUBTLE};
}}
QPushButton:pressed {{
    background: {BORDER};
}}
QPushButton:disabled {{
    color: {BORDER_STRONG};
}}
QPushButton#primary {{
    background: {ACCENT};
    border-color: {ACCENT};
    color: white;
    font-weight: 600;
}}
QPushButton#primary:hover {{
    background: {ACCENT_HOVER};
}}
QPushButton#primary:disabled {{
    background: {BORDER};
    border-color: {BORDER};
    color: {SURFACE};
}}
QPushButton#key {{
    font-family: {MONO};
    font-size: 12pt;
    padding: 0;
    min-height: 44px;
}}
QPushButton#keyOp {{
    font-family: {MONO};
    font-size: 11pt;
    padding: 0;
    min-height: 44px;
    background: {SUBTLE};
    border-color: {SUBTLE};
}}
QPushButton#keyOp:hover {{
    background: {BORDER};
}}
QPushButton#keyFn {{
    font-family: {MONO};
    font-size: 9.5pt;
    padding: 0;
    min-height: 34px;
    color: {MUTED};
    background: transparent;
    border-color: {BORDER};
}}
QPushButton#keyFn:hover {{
    color: {TEXT};
    background: {SUBTLE};
}}
QPushButton#keyEquals {{
    font-family: {MONO};
    font-size: 13pt;
    padding: 0;
    min-height: 44px;
    background: {ACCENT};
    border-color: {ACCENT};
    color: white;
}}
QPushButton#keyEquals:hover {{
    background: {ACCENT_HOVER};
}}

/* Segmented control ------------------------------------------------------ */
QPushButton#segment {{
    border-radius: 0;
    padding: 4px 12px;
    color: {MUTED};
    margin: 0;
}}
QPushButton#segment[pos="left"] {{
    border-top-left-radius: 6px;
    border-bottom-left-radius: 6px;
}}
QPushButton#segment[pos="right"] {{
    border-top-right-radius: 6px;
    border-bottom-right-radius: 6px;
    border-left: none;
}}
QPushButton#segment:checked {{
    background: {TEXT};
    border-color: {TEXT};
    color: {SURFACE};
}}

/* Tables / logs ---------------------------------------------------------- */
QTableWidget {{
    background: {SURFACE};
    border: none;
    gridline-color: transparent;
    selection-background-color: {SUBTLE};
    selection-color: {TEXT};
    font-family: {MONO};
    font-size: 9.5pt;
}}
QTableWidget::item {{
    padding: 4px 6px;
    border-bottom: 1px solid {SUBTLE};
}}
QHeaderView::section {{
    background: {SURFACE};
    border: none;
    border-bottom: 1px solid {BORDER};
    color: {MUTED};
    font-size: 8.5pt;
    font-weight: 600;
    padding: 4px 6px;
}}
QPlainTextEdit#console {{
    background: {SURFACE};
    border: none;
    border-top: 1px solid {BORDER};
    font-family: {MONO};
    font-size: 9pt;
    color: {MUTED};
}}
QScrollBar:vertical {{
    background: transparent;
    width: 8px;
}}
QScrollBar::handle:vertical {{
    background: {BORDER};
    border-radius: 4px;
    min-height: 24px;
}}
QScrollBar::add-line, QScrollBar::sub-line {{
    height: 0;
}}
QSlider::groove:horizontal {{
    height: 3px;
    background: {BORDER};
    border-radius: 1px;
}}
QSlider::handle:horizontal {{
    background: {TEXT};
    width: 12px;
    height: 12px;
    margin: -5px 0;
    border-radius: 6px;
}}
QStatusBar {{
    background: {SURFACE};
    border-top: 1px solid {BORDER};
    color: {MUTED};
    font-size: 9pt;
}}
QToolTip {{
    background: {TEXT};
    color: {SURFACE};
    border: none;
    padding: 4px 6px;
}}
"""
