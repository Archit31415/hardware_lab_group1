# RV32IMF SoC on Nexys A7

[![Verilog](https://img.shields.io/badge/HDL-Verilog--2001-brightgreen)](./modules)
[![ISA](https://img.shields.io/badge/ISA-RV32IM%20%2B%20Zfinx%20FP32-blue)](https://riscv.org/)
[![FPGA](https://img.shields.io/badge/FPGA-Nexys%20A7--100T-orange)](./fpga)
[![Demo](https://img.shields.io/badge/Demo-Video-brown)](https://drive.google.com/drive/folders/1RkgoGpPhKpUf6mTOAp_HomPblsMUi0fi)

A 5-stage pipelined RISC-V processor (`RV32IM` + `Zfinx` single-precision floating point) written in Verilog-2001 and built into an SoC for the Digilent Nexys A7-100T FPGA. It includes a DMA dot-product accelerator and runs an integer/FP32 calculator and a handwritten digit classifier controlled from a desktop GUI.

**Demo:** [Watch the FPGA hardware demo video](https://drive.google.com/drive/folders/1RkgoGpPhKpUf6mTOAp_HomPblsMUi0fi) showcasing the integer/FP32 calculator, handwritten digit classifier, and live CPU vs. MAC speedup on the Nexys A7-100T.

## Architecture

```mermaid
flowchart LR
    GUI["Desktop App (PySide6)"] <-->|"USB-UART & JTAG"| FPGA

    subgraph FPGA["Nexys A7-100T (25 MHz)"]
        IF["IF<br/>BHT + BTB + RAS"] --> ID["ID<br/>Decode & RegFile"]
        ID --> EX["EX<br/>ALU, MUL/DIV, FPU"]
        EX --> MEM["MEM"]
        MEM --> WB["WB"]

        IF <--> IBRAM["16 KB I-BRAM"]
        MEM <--> BUS["MMIO Bus"]
        BUS --> IBRAM
        BUS <--> DBRAM["16 KB Dual-Port D-BRAM"]
        BUS <--> MAC["DMA MAC Accelerator"]
        MAC <-->|"Port B"| DBRAM
        BUS <--> IO["UART, PS/2, GPIO,<br/>7-Seg, Perf Counters"]
    end
```

**Core**
- **5-stage pipeline** (`IF`, `ID`, `EX`, `MEM`, `WB`) with `EX/MEM` and `MEM/WB` forwarding, `WB` to `ID` register bypass, load-use stalls, and branch resolution in `EX`.
- **Branch predictor:** 64-entry 2-bit BHT cascaded into a 64-entry tagged BTB, plus an 8-entry return address stack (RAS) for `JAL`/`JALR` calls and returns.
- **RV32M:** single-cycle 33x33 DSP multiplier and configurable radix-4 (19 cycles) or radix-2 (35 cycles) divider.
- **Zfinx FP32 unit:** IEEE-754 `FADD.S`, `FSUB.S`, `FMUL.S`, and `FDIV.S` using the integer register file (round to nearest-even, 1-cycle add/sub/mul, 15-cycle radix-4 divide, 0-stall bypass for `NaN`/`Inf`/`0`).

**SoC & Accelerator**
- **Memory:** 16 KB instruction BRAM (`0x0000_0000`) and 16 KB dual-port data BRAM (`0x1000_0000`).
- **MAC accelerator (`0x4000_3000`):** reads vectors directly from Data BRAM Port B and computes `N`-element dot products in `2N + 3` cycles. Supports 16-bit signed fixed-point and IEEE-754 FP32 modes.
- **Peripherals (`0x4000_xxxx`):** UART (115200 8N1), PS/2 keyboard controller, 16 switches/LEDs, 8-digit 7-segment display, and 7 hardware performance counters (cycles, instructions, branches, mispredicts, divider stalls, load-use stalls, FP ops).

**Firmware & GUI**
- [`apps/calc.c`](./apps/calc.c): integer and FP32 calculator reporting result bits, cycles, op latency, instructions, and CPI.
- [`apps/nn_demo.c`](./apps/nn_demo.c): `64 -> 16 -> 10` Q8 fixed-point MLP digit classifier (trained on UCI Optdigits) running on either the CPU or the MAC accelerator.
- [`gui/`](./gui): Windows PySide6 app (`RV32 Console`) with a calculator tab, a 560x560 drawing canvas, CPU vs. MAC comparison, and automatic JTAG bitstream switching when changing tabs.

## Results

Measured on the Nexys A7-100T at 25 MHz (derived from the 100 MHz board clock via MMCM) and in cycle-accurate simulation.

| Metric | Value |
| :--- | :--- |
| Timing at 25 MHz | Met (`WNS +3.436 ns`, `WHS +0.031 ns`) |
| FPGA resources | 4,083 LUTs, 1,846 FFs, 8 BRAM tiles, 10 DSP48E1 |
| Branch predictor (`bpred_bench`) | 93.9% fewer mispredicts (44,213 to 2,690), CPI 1.47 to 1.08 |
| Integer `DIV` / FP32 `FDIV.S` (radix-4) | 19 cycles / 15 cycles |
| Digit inference (CPU vs. MAC) | ~8,680 cycles (347 us) vs. ~3,660 cycles (146 us), **2.4x speedup** |
| JTAG firmware switch from GUI | ~5.5 s |
| Verification (`make regress`) | 80k+ random FP32 checks, 8k+ div checks, 1,333/1,333 MAC checks, 56/56 calc checks, 9/9 C test suites |

## Project Structure

| Directory | Contents |
| :--- | :--- |
| [`modules/`](./modules) | Verilog RTL for the core, FPU, branch predictor, MAC accelerator, and peripherals |
| [`apps/`](./apps) | Bare-metal firmware: calculator (`calc.c`), digit classifier (`nn_demo.c`), pi benchmark (`spigot.c`) |
| [`sw/`](./sw) | Startup code (`crt0.S`), linker script, C runtime (`rvsys.c`), and quantized MLP weights |
| [`tb/`](./tb) | Self-checking Verilog testbenches |
| [`tests/`](./tests) | Bare-metal C test programs and FP32 test-vector generator |
| [`fpga/`](./fpga) | Nexys A7 top wrapper, XDC constraints, and Vivado build/program scripts |
| [`gui/`](./gui) | PySide6 desktop app (see [`gui/README.md`](./gui/README.md)) |
| [`scripts/`](./scripts) | NumPy training and Q8 quantization script (`train_mlp.py`) |
| [`sim/`](./sim), [`mem_generator/`](./mem_generator) | Vivado `xsim` flow and extra C benchmarks |

### Key RTL Modules

| File | Purpose |
| :--- | :--- |
| [`modules/rv32im_core.v`](./modules/rv32im_core.v) | 5-stage pipeline top module |
| [`modules/if_id_reg.v`](./modules/if_id_reg.v), [`id_ex_reg.v`](./modules/id_ex_reg.v), [`ex_mem_reg.v`](./modules/ex_mem_reg.v), [`mem_wb_reg.v`](./modules/mem_wb_reg.v) | Stage pipeline registers with stall and flush control |
| [`modules/control_unit.v`](./modules/control_unit.v), [`imm_gen.v`](./modules/imm_gen.v), [`regfile.v`](./modules/regfile.v) | Instruction decoder, immediate generator, 32x32 register file |
| [`modules/forwarding_unit.v`](./modules/forwarding_unit.v), [`hazard_unit.v`](./modules/hazard_unit.v) | Data forwarding and load-use / multi-cycle stall logic |
| [`modules/branch_predictor.v`](./modules/branch_predictor.v) | 64-entry BHT, 64-entry BTB, and 8-entry return address stack |
| [`modules/alu.v`](./modules/alu.v), [`rv32m_mul.v`](./modules/rv32m_mul.v), [`rv32m_div.v`](./modules/rv32m_div.v) | Integer ALU, DSP multiplier, and radix-2/radix-4 divider |
| [`modules/load_align.v`](./modules/load_align.v), [`store_align.v`](./modules/store_align.v) | Byte and halfword load/store alignment |
| [`modules/rv32f_fpu.v`](./modules/rv32f_fpu.v), [`fadd_comb.v`](./modules/fadd_comb.v), [`fmul_comb.v`](./modules/fmul_comb.v) | Zfinx IEEE-754 FP32 execution unit |
| [`modules/mac_accel.v`](./modules/mac_accel.v) | Dual-mode (int16 / FP32) DMA dot-product accelerator |
| [`modules/rv32im_soc_top.v`](./modules/rv32im_soc_top.v), [`mmio_bus.v`](./modules/mmio_bus.v), [`i_bram.v`](./modules/i_bram.v), [`data_bram_dp.v`](./modules/data_bram_dp.v) | SoC top, instruction/data BRAMs, and MMIO address decoder |
| [`modules/uart_ctrl.v`](./modules/uart_ctrl.v), [`ps2_kbd.v`](./modules/ps2_kbd.v), [`gpio_ctrl.v`](./modules/gpio_ctrl.v), [`seg7_ctrl.v`](./modules/seg7_ctrl.v), [`perf_counters.v`](./modules/perf_counters.v) | On-chip peripherals and hardware counters |

## Build and Run

### 1. Simulation (Icarus Verilog + `riscv64-elf-gcc`)

```bash
make regress                  # Run all Verilog testbenches and C tests
make calc                     # Calculator SoC testbench (PS/2 + UART)
make run TEST=bpred_bench     # Compile and simulate tests/<name>.c (add TRACE=1 or VCD=1)
make synth                    # Open-source Yosys Xilinx resource check
```

### 2. FPGA Bitstreams (Vivado)

```bash
make bit-calc                 # Build fpga/out/calc.bit
make bit-nn_demo              # Build fpga/out/nn_demo.bit
make program-calc             # Load bitstream over USB-JTAG
```

Bitstreams are cached in `fpga/out/` and saved only if timing is met. On Windows (Git Bash, using the tools bundled with Vivado):

```bash
<vivado>/Model_Composer/mingw64/bin/make.exe bit-calc \
    RISCV_PREFIX=<vivado>/gnu/riscv/nt/bin/riscv64-unknown-elf- \
    VIVADO=<vivado>/Vivado/bin/vivado.bat
```

### 3. Desktop Demo (`RV32 Console`)

Connect the Nexys A7 on its PROG/UART USB port (with Vivado installed and both `.bit` files built), then run `gui\RV32 Console.bat` or build the executable:

```bat
pip install -r gui\requirements.txt
python gui\app.py
:: or package into gui\dist\RV32 Console.exe (set CONDA_ENV first):
gui\build.bat
```

### 4. Retrain the Digit Model

```bash
python3 scripts/train_mlp.py  # Trains on UCI Optdigits and updates sw/mlp_weights.{c,h}
```