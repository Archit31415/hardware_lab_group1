# ============================================================================
# build.tcl - Vivado non-project build of rv32im_soc_top for the Nexys A7-100T
#
#   vivado -mode batch -source fpga/build.tcl -tclargs <program.hex>
#
# <program.hex> is a 4096-line $readmemh image (e.g. build/example.hex from
# `make build/example.hex`); it is baked into the instruction BRAM.
# Run from the repository root. Outputs go to fpga/out/.
#
# Top level: fpga/nexys_a7_top.v (MMCM 100 -> 25 MHz + rv32im_soc_top).
# The bitstream keeps the name rv32im_soc_top.bit.
# ============================================================================
set part   xc7a100tcsg324-1
set top    nexys_a7_top
set outdir [file normalize fpga/out]
file mkdir $outdir

if {[llength $argv] < 1} {
    puts "usage: vivado -mode batch -source fpga/build.tcl -tclargs <program.hex>"
    exit 1
}
set hex [file normalize [lindex $argv 0]]

read_verilog [glob modules/*.v]
read_verilog fpga/nexys_a7_top.v
set_property include_dirs [file normalize modules] [current_fileset]
read_xdc fpga/nexys_a7.xdc

synth_design -top $top -part $part -include_dirs [file normalize modules] \
    -generic IMEM_INIT=\"$hex\"
opt_design
place_design
phys_opt_design
route_design

report_timing_summary -file $outdir/timing_summary.rpt
report_timing -max_paths 10 -sort_by group -file $outdir/critical_paths.rpt
report_utilization    -file $outdir/utilization.rpt
write_bitstream -force $outdir/rv32im_soc_top.bit
