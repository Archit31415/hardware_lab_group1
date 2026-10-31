# ============================================================================
# mem_generator/Makefile - bare-metal C -> BRAM images for the RV32IMF SoC
#
#   make <program>     compile src/<program>.c and write
#                        imem_dmem/imem.hex  (instruction BRAM, 0x0000_0000)
#                        imem_dmem/dmem.hex  (data BRAM,        0x1000_0000)
#                      plus build/<program>.elf / .dis (disassembly)
#   make all           compile every program (ELF only)
#   make clean
#
# Programs:
#   Commitment tier : fibonacci bubble_sort matmul gcd fir_filter
#   Goal / stretch  : mac_int_bench mac_fp32_bench fpu_test bht_btb_bench
#   Live FPGA demo  : demo_suite   (all benchmarks, selected by SW[2:0])
#
# Toolchain: the first of riscv64-unknown-elf-, riscv32-unknown-elf-,
# riscv64-elf- found on PATH (override: make RISCV_PREFIX=<prefix>).
# Code is compiled for -march=rv32im -mabi=ilp32; FP32 instructions are
# emitted by the .insn wrappers in soc_io.h.
# ============================================================================
RISCV_PREFIX ?= $(firstword $(foreach p,riscv64-unknown-elf- riscv32-unknown-elf- riscv64-elf-,\
                  $(if $(shell command -v $(p)gcc 2>/dev/null),$(p))))
ifeq ($(strip $(RISCV_PREFIX)),)
$(error no RISC-V GCC found (riscv64-unknown-elf-gcc / riscv32-unknown-elf-gcc / riscv64-elf-gcc); set RISCV_PREFIX)
endif

CC      := $(RISCV_PREFIX)gcc
OBJDUMP := $(RISCV_PREFIX)objdump
PYTHON  ?= python3

ARCH    := -march=rv32im -mabi=ilp32
CFLAGS  := -O2 -g -Wall $(ARCH) -ffreestanding -fno-builtin -nostdlib -nostartfiles \
           -mstrict-align -fno-tree-loop-distribute-patterns -I. -Isrc
# binutils >= 2.39 warns about the RWX load segment of a bare-metal image
LD_NOWARN := $(shell $(CC) -Wl,--help 2>/dev/null | grep -q no-warn-rwx-segments && echo -Wl,--no-warn-rwx-segments)
LDFLAGS := -T linker.ld $(LD_NOWARN) -lgcc

BUILD   := build
OUT     := imem_dmem
COMMON  := crt0.S soc_lib.c src/bench.c
DEPS    := $(COMMON) soc_io.h src/bench.h linker.ld

BENCHMARKS := fibonacci bubble_sort matmul gcd fir_filter \
              mac_int_bench mac_fp32_bench fpu_test bht_btb_bench
PROGRAMS   := $(BENCHMARKS) demo_suite
SUITE_SRCS := src/demo_suite.c src/fibonacci.c src/bubble_sort.c src/gcd.c src/mac_int_bench.c \
              src/fpu_test.c src/mac_fp32_bench.c src/matmul.c src/fir_filter.c src/bht_btb_bench.c

.PHONY: all clean $(PROGRAMS)
.PRECIOUS: $(BUILD)/%.elf

all: $(addprefix $(BUILD)/,$(addsuffix .elf,$(PROGRAMS)))

# Program target: ELF -> imem.hex / dmem.hex (always rewritten: the image
# directory holds the most recently selected program)
$(PROGRAMS): %: $(BUILD)/%.elf
	$(PYTHON) bin2hex.py $< $(OUT)
	$(OBJDUMP) -d -M no-aliases,numeric $< > $(BUILD)/$*.dis

$(BUILD)/%.elf: src/%.c $(DEPS)
	@mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -o $@ $(COMMON) $< $(LDFLAGS)

$(BUILD)/demo_suite.elf: $(SUITE_SRCS) $(DEPS)
	@mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DSUITE -o $@ $(COMMON) $(SUITE_SRCS) $(LDFLAGS)

clean:
	rm -rf $(BUILD) $(OUT)
