# ============================================================================
# RV32IM(+Zfinx FP32) 5-stage pipeline + SoC - simulation and C test flow
# (Icarus Verilog)
#
#   make regress                   everything below (core, dividers, FPU, SoCs,
#                                  C tests)
#   make sim                       core machine-code suite, 4 configurations
#                                  (radix-2 / radix-4 divider x predictor off / on)
#   make div                       randomized divider unit test, both engines
#   make fpu                       randomized FP32 unit test (FADD/FSUB/FMUL/FDIV),
#                                  both FDIV engines
#   make soc                       SoC testbench (radix-4 vs radix-2 SoCs side by side)
#   make fpsoc                     FP32 SoC testbench (Zfinx arithmetic, corner cases,
#                                  dual-mode MAC, PERF_FP_OPS)
#   make calc                      keyboard calculator (apps/calc.c) driven over
#                                  PS/2 and UART, checks results + 7-segment
#   make run TEST=<name>           compile tests/<name>.c and run it on the SoC
#        TRACE=1                   ... print every retired instruction
#        VCD=1                     ... dump waves (build/sim/tb_rv32im_sw.vcd)
#        RADIX2=1 / NO_BPRED=1     ... radix-2 divider / branch prediction off
#        SW=<hex>                  ... value on the board switches
#   make test-all                  run every tests/*.c, print a PASS/FAIL summary
#   make test-fp                   run only the FP32 suite tests/fp_*.c
#   make fp-vectors                regenerate tests/fp_vectors.h (FP32 expected
#                                  values, needs python3)
#   make synth [TEST=<name>]       Yosys synth_xilinx resource estimate (program
#                                  image baked into the I-BRAM, default: example)
#   make bit-<name>                Vivado bitstream for apps/ or tests/<name>.c:
#                                  fpga/out/<name>.bit, kept and only rebuilt when
#                                  the program, RTL or fpga/ files change
#   make program-<name>            load fpga/out/<name>.bit over USB-JTAG (builds
#                                  it first if needed)
#        VIVADO=<path>             ... Vivado launcher (default: vivado on PATH)
#   make clean
# ============================================================================
RISCV_PREFIX ?= riscv64-elf-
CC      := $(RISCV_PREFIX)gcc
OBJCOPY := $(RISCV_PREFIX)objcopy
OBJDUMP := $(RISCV_PREFIX)objdump

ARCH_FLAGS := -march=rv32im -mabi=ilp32
CFLAGS  ?= -O2 -g -Wall
CFLAGS  += $(ARCH_FLAGS) -ffreestanding -fno-builtin -nostdlib -nostartfiles \
           -mstrict-align -fno-tree-loop-distribute-patterns -Isw
LDFLAGS := -T sw/link.ld -Wl,--no-warn-rwx-segments -lgcc

IVERILOG := iverilog -g2001 -Wall -I modules -I tb
RTL      := $(wildcard modules/*.v)
HDRS     := modules/rv32im_defs.vh tb/rv_asm.vh
TESTS    := $(basename $(notdir $(wildcard tests/*.c)))
FP_TESTS := $(filter fp_%,$(TESTS))
RT_SRC   := sw/crt0.S sw/rvsys.c

SW_DEFS  := $(if $(RADIX2),-DTB_RADIX2) $(if $(NO_BPRED),-DTB_NO_BPRED)
SW_TAG   := $(if $(RADIX2),_r2)$(if $(NO_BPRED),_nobp)
SW_VVP   := build/sim/tb_sw$(SW_TAG).vvp
SIMARGS  := $(if $(TRACE),+TRACE) $(if $(VCD),+VCD) $(if $(MAX_CYCLES),+MAX_CYCLES=$(MAX_CYCLES)) \
            $(if $(SW),+SW=$(SW))

CORE_CFGS := r2_nobp r4_nobp r2_bp r4_bp
cfg_defs   = $(if $(findstring r4,$(1)),-DTB_RADIX4) $(if $(findstring _bp,$(1)),-DTB_BPRED)

.PHONY: regress sim div fpu soc fpsoc calc run test-all test-fp fp-vectors synth clean nn
.PRECIOUS: build/%.elf build/%.hex

regress: sim div fpu soc fpsoc calc test-all

# ---- core machine-code suite ------------------------------------------------
sim: $(addprefix build/sim/core_,$(addsuffix .vvp,$(CORE_CFGS)))
	@for c in $(CORE_CFGS); do (cd build/sim && vvp -n core_$$c.vvp | grep -E "Config|Cycles|FAIL|PASSED|ERROR"); done

build/sim/core_%.vvp: $(RTL) $(HDRS) tb/tb_rv32im_core.v
	@mkdir -p build/sim
	$(IVERILOG) $(call cfg_defs,$*) -o $@ $(RTL) tb/tb_rv32im_core.v

# ---- divider unit test ---------------------------------------------------------
div: build/sim/div_r2.vvp build/sim/div_r4.vvp
	@vvp -n build/sim/div_r2.vvp | grep -v finish
	@vvp -n build/sim/div_r4.vvp | grep -v finish

build/sim/div_r2.vvp: modules/rv32m_div.v modules/rv32im_defs.vh tb/tb_rv32m_div.v
	@mkdir -p build/sim
	$(IVERILOG) -o $@ modules/rv32m_div.v tb/tb_rv32m_div.v

build/sim/div_r4.vvp: modules/rv32m_div.v modules/rv32im_defs.vh tb/tb_rv32m_div.v
	@mkdir -p build/sim
	$(IVERILOG) -DTB_RADIX4 -o $@ modules/rv32m_div.v tb/tb_rv32m_div.v

# ---- FPU unit test ------------------------------------------------------------
FPU_RTL := modules/rv32f_fpu.v modules/fadd_comb.v modules/fmul_comb.v

fpu: build/sim/fpu_r2.vvp build/sim/fpu_r4.vvp
	@vvp -n build/sim/fpu_r2.vvp | grep -v finish
	@vvp -n build/sim/fpu_r4.vvp | grep -v finish

build/sim/fpu_r2.vvp: $(FPU_RTL) modules/rv32im_defs.vh tb/tb_rv32f_fpu.v
	@mkdir -p build/sim
	$(IVERILOG) -o $@ $(FPU_RTL) tb/tb_rv32f_fpu.v

build/sim/fpu_r4.vvp: $(FPU_RTL) modules/rv32im_defs.vh tb/tb_rv32f_fpu.v
	@mkdir -p build/sim
	$(IVERILOG) -DTB_RADIX4 -o $@ $(FPU_RTL) tb/tb_rv32f_fpu.v

# ---- SoC testbench ---------------------------------------------------------------
soc: build/sim/soc.vvp
	cd build/sim && vvp -n soc.vvp

build/sim/soc.vvp: $(RTL) $(HDRS) tb/tb_rv32im_soc.v
	@mkdir -p build/sim
	$(IVERILOG) -o $@ $(RTL) tb/tb_rv32im_soc.v

fpsoc: build/sim/fpsoc.vvp
	cd build/sim && vvp -n fpsoc.vvp

build/sim/fpsoc.vvp: $(RTL) $(HDRS) tb/tb_rv32imf_soc.v
	@mkdir -p build/sim
	$(IVERILOG) -o $@ $(RTL) tb/tb_rv32imf_soc.v

# ---- keyboard calculator ------------------------------------------------------------
calc: build/sim/calc.vvp build/calc.hex
	cd build/sim && vvp -n calc.vvp +HEX=../calc.hex $(if $(VCD),+VCD)

build/sim/calc.vvp: $(RTL) $(HDRS) tb/tb_calc.v
	@mkdir -p build/sim
	$(IVERILOG) -o $@ $(RTL) tb/tb_calc.v

# ---- neural network ML demo ---------------------------------------------------------
nn: $(SW_VVP) build/nn_demo.hex
	cd build/sim && vvp -n $(notdir $(SW_VVP)) +HEX=../nn_demo.hex +MAX_CYCLES=200000

# ---- C programs on the SoC ---------------------------------------------------------
$(SW_VVP): $(RTL) $(HDRS) tb/tb_rv32im_sw.v
	@mkdir -p build/sim
	$(IVERILOG) $(SW_DEFS) -o $@ $(RTL) tb/tb_rv32im_sw.v

build/%.elf: tests/%.c $(RT_SRC) sw/rvsys.h sw/link.ld
	@mkdir -p build
	$(CC) $(CFLAGS) -o $@ $(RT_SRC) $< $(LDFLAGS)

# interactive applications (not part of test-all: they wait for keyboard input)
NN_SRCS := $(wildcard sw/mlp_*.c) $(wildcard sw/nn_*.c)
build/nn_demo.elf: apps/nn_demo.c $(RT_SRC) sw/rvsys.h sw/link.ld $(NN_SRCS)
	@mkdir -p build
	$(CC) $(CFLAGS) -o $@ $(RT_SRC) $(NN_SRCS) $< $(LDFLAGS)

build/%.elf: apps/%.c $(RT_SRC) sw/rvsys.h sw/link.ld
	@mkdir -p build
	$(CC) $(CFLAGS) -o $@ $(RT_SRC) $< $(LDFLAGS)

build/%.hex: build/%.elf
	$(OBJCOPY) -O binary -j .text -j .rodata -j .data $< build/$*.bin
	python3 sw/bin2hex.py build/$*.bin $@
	$(OBJDUMP) -d -M no-aliases,numeric $< > build/$*.dis

run: $(SW_VVP) build/$(TEST).hex
	@test -n "$(TEST)" || (echo "usage: make run TEST=<name of tests/*.c>"; exit 1)
	cd build/sim && vvp -n $(notdir $(SW_VVP)) +HEX=../$(TEST).hex $(SIMARGS)

# $(call run_tests,<names>): run each program, print PASS/FAIL and a summary
define run_tests
	@pass=0; fail=0; \
	for t in $(1); do \
	  if (cd build/sim && vvp -n $(notdir $(SW_VVP)) +HEX=../$$t.hex $(SIMARGS)) | grep -q '\*\*\* PASS'; then \
	    echo "PASS  $$t"; pass=$$((pass+1)); \
	  else \
	    echo "FAIL  $$t   (make run TEST=$$t for details)"; fail=$$((fail+1)); \
	  fi; \
	done; \
	echo "$$pass passed, $$fail failed"; test $$fail -eq 0
endef

test-all: $(SW_VVP) $(addprefix build/,$(addsuffix .hex,$(TESTS)))
	$(call run_tests,$(TESTS))

test-fp: $(SW_VVP) $(addprefix build/,$(addsuffix .hex,$(FP_TESTS)))
	$(call run_tests,$(FP_TESTS))

# FP32 test-suite expected values (generated file is checked in)
fp-vectors:
	python3 tests/gen_fp_vectors.py

$(addprefix build/,$(addsuffix .elf,$(FP_TESTS))): tests/fp_test.h tests/fp_vectors.h

# ---- synthesis check (open-source; Vivado flow: fpga/build.tcl) ----------------
SYNTH_HEX := build/$(if $(TEST),$(TEST),example).hex
synth: $(SYNTH_HEX)
	@mkdir -p build
	yosys -q -l build/synth.log -p "read_verilog -Imodules $(RTL); \
	  chparam -set IMEM_INIT \"$(abspath $(SYNTH_HEX))\" rv32im_soc_top; \
	  synth_xilinx -top rv32im_soc_top -family xc7 -flatten; stat" > /dev/null
	@awk '/Printing statistics/{f=1} f' build/synth.log | \
	  grep -E "^ +[0-9]+ +(LUT|FD|RAMB|RAM32|RAM64|DSP|CARRY)" | sort -u -k2

# ---- FPGA bitstreams (Vivado) -------------------------------------------------------
# One bitstream per program, cached in fpga/out/<name>.bit. fpga/build.tcl only
# writes it when timing is met, so a cached file is always a good one.
VIVADO    ?= vivado
FPGA_DEPS := $(RTL) modules/rv32im_defs.vh fpga/nexys_a7_top.v fpga/nexys_a7.xdc fpga/build.tcl
.PRECIOUS: fpga/out/%.bit

bit-%: fpga/out/%.bit
	@echo "Bitstream: $<"

fpga/out/%.bit: build/%.hex $(FPGA_DEPS)
	@mkdir -p fpga/out
	$(VIVADO) -mode batch -nojournal -log fpga/out/$*.log -source fpga/build.tcl -tclargs $< $@

program-%: fpga/out/%.bit
	$(VIVADO) -mode batch -nojournal -log fpga/out/program.log -source fpga/program.tcl -tclargs $<

clean:
	rm -rf build
