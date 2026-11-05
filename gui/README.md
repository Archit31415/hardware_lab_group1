# RV32 Console: desktop app for the RV32IMF SoC

A Windows app (PySide6) that talks to the Nexys A7 over the USB-UART at
115200 8N1. It has two tabs:

- **Calculator.** A keypad and expression field on the left. The right side
  shows the result, its bit pattern and the cost on the core: cycles,
  hardware-op latency, instructions and CPI. A history table lists earlier
  operations. Talks to `apps/calc.c`.
- **Digit recognition.** A 560 × 560 drawing canvas. The drawing is cropped,
  resized and centred into the model input, previewed, and sent to the board.
  The tab shows the predicted digit, confidence, cycles, MAC busy cycles and
  a CPU-vs-MAC-accelerator comparison ("Run both"). Talks to `apps/nn_demo.c`.

The board runs one firmware at a time, so the app reprograms the FPGA whenever
you change tabs. A banner shows the load, the tab unlocks once the board prints
its ready line, and the status bar shows the firmware that is loaded.

## Run it

Use the **RV32 Console** shortcut on the Desktop, `RV32 Console.bat`, or
`dist\RV32 Console.exe` directly. The app connects to the board's serial port
(the Digilent board shows up as a "USB Serial Port") and loads the calculator
firmware by itself. From source, with the `cv1` conda environment:

```bat
conda activate cv1
python app.py
```

**Console** shows the raw serial traffic. `--no-program` opens the app without
connecting or programming; changing tabs still programs the board.

It needs three things:

- `fpga\out\calc.bit` and `fpga\out\nn_demo.bit`, from `make bit-calc` and
  `make bit-nn_demo`. They are not in git. The app finds them by walking up from
  its own folder, so keep the exe inside the repository and use a shortcut.
- Vivado installed, for `xsdb` and `hw_server` (searched on `PATH`, then under
  `C:\AMDDesignTools` and `C:\Xilinx`). The app starts `hw_server` once and
  leaves it running, which keeps later loads fast.
- The board on the PROG/UART USB port. If it is off, a banner offers **Retry**.

After rebuilding a bitstream, nothing else changes: the app loads whatever file
is in `fpga\out`.

## Build the exe

```bat
build.bat
```

This uses `%USERPROFILE%\miniconda3\envs\cv1` by default. To use another
environment, set `CONDA_ENV` first. The environment needs PySide6, Pillow and
PyInstaller (see `requirements.txt`). Output: `dist\RV32 Console.exe`.

Three conda quirks are handled for you:

- conda-forge's `icu` package installs an `icuuc.dll` that breaks PySide6 ("DLL
  load failed ... procedure could not be found"). `app.py` loads the Windows
  copy first, and the spec file leaves conda's ICU out of the exe.
- That same conflict stops PyInstaller's PySide6 hook from finding Qt's plugins.
  The build still succeeds (`WARNING: QtLibraryInfo(PySide6): failed to obtain
  Qt library info`), so the spec file bundles the plugins itself. Without
  `qwindows.dll` the exe fails at startup.
- The app doesn't use numpy. In a conda environment, numpy would pull about
  500 MB of Intel MKL into the exe, so the spec file excludes it.

## Serial protocols

| Firmware | PC → board | Board → PC |
| --- | --- | --- |
| `calc.c` | one text line + `\n` (e.g. `12 * 34`, `float`, `clear`) | echo, `= result`, `  int32 0x… \| N cycles \| hw op: K cycles`, optional `  note:` / `  overflow:` / `error:`, then the prompt `> ` |
| `nn_demo.c` | `0x55`, mode (0 = CPU, 1 = MAC), 64 pixels (8 × 8, 0–255) | 20 bytes: `0xAA`, digit, confidence, cycles, instructions, MAC cycles (uint32 little-endian), 4 reserved, XOR checksum |

`calc.c` also prints a line with the other counters for the same window:

```
  perf: inst=14 br=2 mis=1 div=17 lu=0
```

These are instructions retired, branches, mispredictions, divider stall cycles
and load-use stall cycles. The panel shows instructions and CPI from it; the
rest are visible in the **Console** view.

The confidence from `nn_demo.c` is the softmax probability of the winning digit
in percent (10–99), computed from the logits in integer arithmetic. It is the
model's own estimate, so it can still be high on a wrong answer.

### Input formats

The board always receives the 8 × 8 input, because that is all `nn_demo.c`
accepts. The selector only changes the preview.

- **8 × 8** (default): what `nn_demo.c` is trained on (UCI optdigits). The
  digit is fitted into a 32 × 32 bitmap and each 4 × 4 block is counted, giving
  0–16 per block, which is scaled by 16.
- **28 × 28**: MNIST framing, preview only. The digit is fitted into 20 × 20
  (aspect ratio kept), padded by 4 px on each side and centred by centre of
  mass. Sending it needs firmware with a 28 × 28 model (`send_frame` already
  supports the frame: `0x56`, mode, 784 pixels).

## Files

| File | Contents |
| --- | --- |
| `app.py` | Main window: top bar, tabs, port selection, console |
| `calc_tab.py` | Calculator tab and `calc.c` reply parser |
| `digit_tab.py` | Drawing canvas, input preview, classification |
| `preprocess.py` | Drawing → 28 × 28 / 8 × 8 model input (Pillow only) |
| `fpga_loader.py` | Loads `fpga/out/<firmware>.bit` over JTAG with `xsdb` |
| `serial_link.py` | Serial port, text/packet demultiplexer |
| `style.py`, `widgets.py` | Stylesheet and shared widgets |
| `rv32_console.spec`, `build.bat`, `app_icon.ico` | PyInstaller build |
| `RV32 Console.bat` | Launcher |
