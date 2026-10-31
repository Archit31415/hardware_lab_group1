# ============================================================================
# sim/Makefile - simulation (Vivado xsim) and FPGA build / programming flow
# for the 5-stage RV32IMF SoC (rv32im_soc_top) on the Digilent Nexys A7-100T.
#
#   ../modules        RTL (+ rv32im_defs.vh)
#   ../tb             testbenches (tb_soc_prog.v, tb_rv32imf_soc.v, rv_asm.vh)
#   ../mem_generator  bare-metal C programs -> imem_dmem/imem.hex, dmem.hex
#   ../constraints    nexys_a7_100t.xdc
#
# Simulation (each target compiles the C program, copies imem.hex / dmem.hex
# here, compiles / elaborates the RTL when needed and runs xsim):
#   make fibonacci | bubble_sort | matmul | gcd | fir_filter
#   make mac_int_bench | mac_fp32_bench | fpu_test | bht_btb_bench
#   make demo_suite [SW=800<n>]     n = SW[2:0] test select (8000 = test 0)
#   make soc_regression             self-checking machine-code FP32 SoC test +
#                                   every program on radix-4 and radix-2 SoCs
#
#   Options:  RADIX4=1|0   16-cycle radix-4 (default) / 32-cycle radix-2 divider
#             BPRED=1|0    dynamic branch prediction on (default) / off
#             SW=<hex>     slide-switch value (default 8000: SW[15] single-shot)
#             GUI=1        open the xsim waveform GUI instead of -runall
#             MAX_CYCLES=<n>
#   e.g.  make gcd RADIX4=0        make bubble_sort GUI=1
#
# FPGA (Vivado non-project batch mode, part xc7a100tcsg324-1):
#   make synth     PROG=<program>   synthesis + utilization_synth.txt only
#   make bitstream PROG=<program>   full build -> build/rv32im_soc.bit with the
#                                   program baked into the BRAMs (default demo_suite)
#   make program                    load build/rv32im_soc.bit over USB-JTAG
#   make uart_monitor               live UART console (/dev/ttyUSB1, 115200 8N1)
#                                   UART_DEV=/dev/ttyUSBx to override
#   make clean
# ============================================================================

# ---- Paths -------------------------------------------------------------------
MODULES   := ../modules
TB_DIR    := ../tb
MEM_GEN   := ../mem_generator
INC_DIR   := $(MODULES)
IMG_DIR   := $(MEM_GEN)/imem_dmem
BUILD_DIR := build

# ---- Tools ---------------------------------------------------------------------
XVLOG  := xvlog
XELAB  := xelab
XSIM   := xsim
VIVADO := vivado

BFLAGS = -i $(INC_DIR) -i $(TB_DIR) -f filelist.txt

# ---- Options -------------------------------------------------------------------
RADIX4     ?= 1
BPRED      ?= 1
SW         ?= 8000
MAX_CYCLES ?= 5000000
GUI        ?= 0
PROG       ?= demo_suite
UART_DEV   ?= /dev/ttyUSB1
UART_BAUD  := 115200

# UART bit time: 4 clocks in simulation (fast), 868 = 100 MHz / 115200 baud
# on the board (passed to synth_design by build_fpga.tcl)
SIM_CLKS_PER_BIT := 4
HW_CLKS_PER_BIT  := 868

BENCHMARKS := fibonacci bubble_sort matmul gcd fir_filter \
              mac_int_bench mac_fp32_bench fpu_test bht_btb_bench
PROGRAMS   := $(BENCHMARKS) demo_suite

# ---- Elaboration / run ---------------------------------------------------------
TOP         := tb_soc_prog
SNAPSHOT    := $(TOP)_r$(RADIX4)_bp$(BPRED)
XELAB_FLAGS :=
GENERICS    := -generic_top "USE_RADIX4=$(RADIX4)" \
               -generic_top "USE_BPRED=$(BPRED)" \
               -generic_top "CLKS_PER_BIT=$(SIM_CLKS_PER_BIT)"
PLUSARGS    := -testplusarg SW=$(SW) -testplusarg MAX_CYCLES=$(MAX_CYCLES)

ifeq ($(GUI),1)
XELAB_FLAGS += -debug typical
SNAPSHOT    := $(SNAPSHOT)_dbg
RUN          = $(XSIM) $(SNAPSHOT) $(PLUSARGS) -gui
else
RUN          = $(XSIM) $(SNAPSHOT) $(PLUSARGS) -runall -log stdout
endif

SOURCES := $(wildcard $(MODULES)/*.v $(MODULES)/*.vh $(TB_DIR)/*.v $(TB_DIR)/*.vh)

.PHONY: help $(PROGRAMS) soc_regression synth bitstream program uart_monitor clean

help:
	@sed -n '2,/^# =====/p' Makefile | sed '$$d' | sed 's/^# \{0,1\}//'

# ---- xvlog / xelab (re-run only when sources or options change) ---------------
compile.stamp: filelist.txt $(SOURCES)
	$(XVLOG) $(BFLAGS)
	@touch $@

elab_$(SNAPSHOT).stamp: compile.stamp
	$(XELAB) $(TOP) -s $(SNAPSHOT) $(XELAB_FLAGS) $(GENERICS)
	@touch $@

elab_tb_rv32imf_soc.stamp: compile.stamp
	$(XELAB) tb_rv32imf_soc -s tb_rv32imf_soc_snap
	@touch $@

# ---- Program simulation --------------------------------------------------------
$(PROGRAMS): elab_$(SNAPSHOT).stamp
	$(MAKE) $@ -C$(MEM_GEN)
	cp $(IMG_DIR)/imem.hex $(IMG_DIR)/dmem.hex .
	$(RUN)

# ---- Full self-checking regression -------------------------------------------------
# 1. tb_rv32imf_soc: machine-code FP32 / MAC / forwarding test on radix-4 and
#    radix-2 SoCs side by side
# 2. every program (demo_suite: all tests, SW = 8007) with RADIX4 = 1 and 0
soc_regression: elab_tb_rv32imf_soc.stamp
	@mkdir -p $(BUILD_DIR)
	@pass=0; fail=0; \
	if $(XSIM) tb_rv32imf_soc_snap -runall -log $(BUILD_DIR)/reg_tb_rv32imf_soc.log > /dev/null 2>&1 && \
	   grep -q "ALL FP32 SOC TESTS PASSED" $(BUILD_DIR)/reg_tb_rv32imf_soc.log; then \
	  echo "PASS  tb_rv32imf_soc (machine-code FP32 SoC test)"; pass=$$((pass+1)); \
	else \
	  echo "FAIL  tb_rv32imf_soc   (see $(BUILD_DIR)/reg_tb_rv32imf_soc.log)"; fail=$$((fail+1)); \
	fi; \
	for r in 1 0; do \
	  for p in $(PROGRAMS); do \
	    sw=8000; if [ $$p = demo_suite ]; then sw=8007; fi; \
	    log=$(BUILD_DIR)/reg_$${p}_radix$$( [ $$r = 1 ] && echo 4 || echo 2 ).log; \
	    if $(MAKE) --no-print-directory $$p RADIX4=$$r BPRED=1 GUI=0 SW=$$sw > $$log 2>&1 && \
	       grep -q '\*\*\* PASS \*\*\*' $$log; then \
	      echo "PASS  $$p (RADIX4=$$r)"; pass=$$((pass+1)); \
	    else \
	      echo "FAIL  $$p (RADIX4=$$r)   (see $$log)"; fail=$$((fail+1)); \
	    fi; \
	  done; \
	done; \
	echo "--------------------------------------------"; \
	echo "soc_regression: $$pass passed, $$fail failed"; \
	test $$fail -eq 0

# ---- FPGA synthesis / bitstream / programming ------------------------------------
fpga_images:
	@echo " $(PROGRAMS) " | grep -q " $(PROG) " || \
	  { echo "PROG must be one of: $(PROGRAMS)"; exit 1; }
	$(MAKE) $(PROG) -C$(MEM_GEN)
	@mkdir -p $(BUILD_DIR)
	cp $(IMG_DIR)/imem.hex $(IMG_DIR)/dmem.hex $(BUILD_DIR)/

synth: fpga_images
	$(VIVADO) -mode batch -nojournal -log $(BUILD_DIR)/vivado_synth.log \
	  -source build_fpga.tcl -tclargs $(BUILD_DIR) synth $(RADIX4) $(BPRED)

bitstream: fpga_images
	$(VIVADO) -mode batch -nojournal -log $(BUILD_DIR)/vivado_build.log \
	  -source build_fpga.tcl -tclargs $(BUILD_DIR) bitstream $(RADIX4) $(BPRED)

program:
	$(VIVADO) -mode batch -nojournal -log $(BUILD_DIR)/vivado_program.log \
	  -source program_fpga.tcl -tclargs $(BUILD_DIR)/rv32im_soc.bit

uart_monitor:
	@test -c $(UART_DEV) || { echo "$(UART_DEV) not found: is the board connected? (ls /dev/ttyUSB*)"; exit 1; }
	@echo "UART monitor on $(UART_DEV), $(UART_BAUD) 8N1 - press Ctrl-C to quit"
	stty -F $(UART_DEV) $(UART_BAUD) cs8 -cstopb -parenb -crtscts -ixon -ixoff raw -echo
	cat $(UART_DEV)

.PHONY: fpga_images

clean:
	rm -rf xsim.dir .Xil $(BUILD_DIR) *.stamp *.jou *.log *.pb *.wdb webtalk* stdout imem.hex dmem.hex
	$(MAKE) clean -C$(MEM_GEN)
