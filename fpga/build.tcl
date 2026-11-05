# ============================================================================
# build.tcl - Vivado non-project build of rv32im_soc_top for the Nexys A7-100T
#
#   vivado -mode batch -source fpga/build.tcl -tclargs <program.hex> [<copy.bit>]
#
# <program.hex> is a 4096-line $readmemh image (e.g. build/example.hex from
# `make build/example.hex`); it is baked into the instruction BRAM.
# Run from the repository root. Outputs go to fpga/out/.
#
# Top level: fpga/nexys_a7_top.v (MMCM 100 -> 25 MHz + rv32im_soc_top).
# The bitstream keeps the name rv32im_soc_top.bit. With <copy.bit> (used by
# `make bit-<name>`), it is also saved there, but only if setup and hold
# timing are met, so a saved bitstream can be reused without rebuilding.
# ============================================================================
# Use up to 8 threads (Vivado's maximum; the default is 2 on Windows)
set_param general.maxThreads 8

set part   xc7a100tcsg324-1
set top    nexys_a7_top
set outdir [file normalize fpga/out]
file mkdir $outdir

if {[llength $argv] < 1} {
    puts "usage: vivado -mode batch -source fpga/build.tcl -tclargs <program.hex> \[<copy.bit>\]"
    exit 1
}
set hex [file normalize [lindex $argv 0]]
set copy [expr {[llength $argv] >= 2 ? [file normalize [lindex $argv 1]] : ""}]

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

set wns [get_property SLACK [get_timing_paths -setup -max_paths 1 -nworst 1]]
set whs [get_property SLACK [get_timing_paths -hold  -max_paths 1 -nworst 1]]
puts "TIMING: WNS = $wns ns, WHS = $whs ns"
if {$copy ne ""} {
    if {$wns < 0 || $whs < 0} {
        puts "ERROR: timing not met, $copy not written (see $outdir/timing_summary.rpt)"
        exit 1
    }
    file mkdir [file dirname $copy]
    file copy -force $outdir/rv32im_soc_top.bit $copy
    puts "Saved $copy"
}
