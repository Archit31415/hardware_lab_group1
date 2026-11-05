# RV32IMF SoC on the Nexys A7

A 5-stage pipelined RISC-V processor (RV32IM plus IEEE-754 FP32 in the Zfinx
style) in Verilog-2001, built into a system-on-chip for the Digilent Nexys
A7-100T. It runs a calculator and a handwritten digit classifier, both driven
from a Windows desktop app.

Hardware lab course project, group 1.

## What's in the system

**Core**
- 5-stage pipeline with EX/MEM and MEM/WB forwarding, load-use stalls and branch
  resolution in EX
- RV32M: 33×33 DSP-mapped multiplier, radix-2 or radix-4 divider (`USE_RADIX4`)
- FP32 unit: FADD, FSUB, FMUL, FDIV on the shared integer register file
- Branch prediction: 64-entry BHT cascaded into a 64-entry BTB, 8-entry return
  address stack

**SoC**
- 16 KB instruction BRAM, 16 KB dual-port data BRAM
- MMIO bus with UART (115200 8N1), GPIO, 8-digit 7-segment display, PS/2-style
  keyboard input and performance counters
- MAC accelerator: DMA dot products, 16-bit integer and FP32 modes

**Applications**
- `apps/calc.c`: integer and FP32 calculator with per-operation cycle and
  instruction counts
- `apps/nn_demo.c`: 8×8 digit classifier (64 → 16 → 10 MLP, Q8 fixed point), run
  on the CPU or the MAC accelerator
- `gui/`: desktop app with a tab for each, see [gui/README.md](gui/README.md)

## Results

Measured on the board at 25 MHz, except where noted.

| Metric | Value |
|---|---|
| Timing at 25 MHz | Met: WNS +3.436 ns, WHS +0.031 ns |
| Resources | 4,083 LUTs, 1,846 flip-flops, 8 BRAM tiles, 10 DSP48 |
| Integer `DIV` (radix-4) | 19 cycles |
| Digit inference, CPU | about 8,680 cycles (347 µs) |
| Digit inference, MAC accelerator | about 3,660 cycles (146 µs) |
| MAC speedup on inference | about 2.4× |
| Firmware switch from the app | about 5.5 s |
| Calculator testbench (simulation) | 56 of 56 checks pass |
| MAC accelerator testbench (simulation) | 1,333 of 1,333 checks pass |

## Running the demo

Requires Windows, Vivado (2025.2 used here), the board on its PROG/UART USB port,
and the saved bitstreams (see [Build](#build)).

Run `gui\RV32 Console.bat` or `gui\dist\RV32 Console.exe`. The app connects to
the board and loads the calculator. Selecting a tab loads the firmware for that
tab.

- **Calculator:** keypad and expression entry on the left; the result, bit
  pattern, cycles, hardware-op latency, instructions and CPI on the right.
- **Digit recognition:** draw on the 560 × 560 canvas. The app shows the
  prediction, confidence, cycles and MAC cycles, and can compare the CPU with
  the accelerator. The predicted digit also appears on the rightmost 7-segment
  digit.

The exe and bitstreams are generated files, so they are not in git. Build them
first on a fresh clone.

## Build

### Simulation (Icarus Verilog, `riscv64-elf-gcc`)

```bash
make regress            # everything
make calc               # calculator testbench
make run TEST=<name>    # one C program from tests/
```

### Bitstreams (Vivado)

```bash
make bit-calc           # builds fpga/out/calc.bit
make bit-nn_demo        # builds fpga/out/nn_demo.bit
make program-calc       # loads it over USB-JTAG, building first if needed
```

A bitstream is rebuilt only when its program, the RTL or the `fpga/` files
change. It is saved only if timing is met.

On Windows, Vivado includes the tools these targets need. From Git Bash, with
`<vivado>` as the install folder that contains `Vivado/`, `gnu/` and
`Model_Composer/`:

```bash
<vivado>/Model_Composer/mingw64/bin/make.exe bit-calc \
    RISCV_PREFIX=<vivado>/gnu/riscv/nt/bin/riscv64-unknown-elf- \
    VIVADO=<vivado>/Vivado/bin/vivado.bat
```

### Desktop app

```bat
gui\build.bat
```

This needs a Python environment with the packages in `gui/requirements.txt`.
Set `CONDA_ENV` to its folder.

### Digit model

`scripts/train_mlp.py` trains the MLP on the UCI optdigits dataset with NumPy and
regenerates `sw/mlp_weights.c` and `sw/mlp_weights.h`.

## Repository layout

| Path | Contents |
|---|---|
| `modules/` | RTL: core, peripherals, SoC top |
| `apps/` | Application firmware: calculator, digit classifier, π spigot benchmark |
| `sw/` | Bare-metal runtime, linker script, model weights |
| `tests/` | C test programs |
| `tb/` | Testbenches |
| `fpga/` | Board top, constraints, Vivado build and programming scripts |
| `gui/` | Desktop app |
| `scripts/` | Model training |
| `constraints/`, `sim/`, `mem_generator/` | Parallel Vivado xsim flow and benchmark programs |
