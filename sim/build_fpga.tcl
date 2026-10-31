# ============================================================================
# build_fpga.tcl - Vivado non-project build of rv32im_soc_top for the
# Digilent Nexys A7-100T (xc7a100tcsg324-1). Invoked by `make bitstream` /
# `make synth` in sim/:
#
#   vivado -mode batch -source build_fpga.tcl \
#          -tclargs <build_dir> <synth|bitstream> <USE_RADIX4> <USE_BPRED>
#
# <build_dir> must contain imem.hex and dmem.hex (copied there by the
# Makefile from ../mem_generator/imem_dmem). They are passed to the SoC as
# IMEM_INIT / DMEM_INIT, so $readmemh initialises the instruction and data
# BRAMs inside the synthesized bitstream - the program runs straight out of
# configuration, no loader needed.
#
# Outputs in <build_dir>:
#   utilization_synth.txt, timing_summary_synth.txt   (after synthesis)
#   utilization_report.txt, utilization_hier.txt,
#   timing_summary.txt, rv32im_soc.bit                (after routing)
# ============================================================================
set script_dir [file dirname [file normalize [info script]]]
set root_dir   [file normalize $script_dir/..]
set src_dir    $root_dir/modules
set xdc_file   $root_dir/constraints/nexys_a7_100t.xdc
set part       xc7a100tcsg324-1
set top        nexys_a7_top     ;# MMCM (25 MHz) + rv32im_soc_top

set build_dir  [file normalize [expr {[llength $argv] > 0 ? [lindex $argv 0] : "$script_dir/build"}]]
set mode       [expr {[llength $argv] > 1 ? [lindex $argv 1] : "bitstream"}]
set use_radix4 [expr {[llength $argv] > 2 ? [lindex $argv 2] : 1}]
set use_bpred  [expr {[llength $argv] > 3 ? [lindex $argv 3] : 1}]

set imem_hex $build_dir/imem.hex
set dmem_hex $build_dir/dmem.hex
foreach f [list $imem_hex $dmem_hex] {
    if {![file exists $f]} {
        puts "ERROR: $f not found - run `make bitstream PROG=<program>` from sim/"
        exit 1
    }
}
file mkdir $build_dir

puts "=============================================================="
puts " Building $top for $part ($mode)"
puts "   sources    : $src_dir/*.v"
puts "   constraints: $xdc_file"
puts "   imem / dmem: $imem_hex / $dmem_hex"
puts "   USE_RADIX4=$use_radix4 USE_BPRED=$use_bpred SoC clock 25 MHz (MMCM), 115200 baud"
puts "=============================================================="

# ---- Synthesis -----------------------------------------------------------------
read_verilog [glob $src_dir/*.v]
read_verilog $root_dir/fpga/nexys_a7_top.v
read_xdc $xdc_file

synth_design -top $top -part $part -include_dirs $src_dir \
    -generic IMEM_INIT=\"$imem_hex\" \
    -generic DMEM_INIT=\"$dmem_hex\" \
    -generic USE_RADIX4=$use_radix4 \
    -generic USE_BPRED=$use_bpred

report_utilization    -file $build_dir/utilization_synth.txt
report_timing_summary -file $build_dir/timing_summary_synth.txt

proc print_resources {stage} {
    set luts [llength [get_cells -hierarchical -quiet -filter {REF_NAME =~ LUT*}]]
    set ffs  [llength [get_cells -hierarchical -quiet -filter {REF_NAME =~ FD*}]]
    set dsps [llength [get_cells -hierarchical -quiet -filter {REF_NAME == DSP48E1}]]
    set b36  [llength [get_cells -hierarchical -quiet -filter {REF_NAME == RAMB36E1}]]
    set b18  [llength [get_cells -hierarchical -quiet -filter {REF_NAME == RAMB18E1}]]
    puts "Resources ($stage): LUT $luts, FF $ffs, DSP48E1 $dsps, RAMB36E1 $b36, RAMB18E1 $b18"
}
print_resources "post-synthesis"

if {$mode eq "synth"} {
    puts "Synthesis done: $build_dir/utilization_synth.txt, $build_dir/timing_summary_synth.txt"
    exit 0
}

# ---- Implementation ----------------------------------------------------------------
opt_design
place_design
phys_opt_design
route_design

report_utilization                -file $build_dir/utilization_report.txt
report_utilization -hierarchical  -file $build_dir/utilization_hier.txt
report_timing_summary             -file $build_dir/timing_summary.txt
print_resources "post-route"

set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
write_bitstream -force $build_dir/rv32im_soc.bit

puts "=============================================================="
puts " Bitstream : $build_dir/rv32im_soc.bit"
puts " Reports   : utilization_report.txt, timing_summary.txt"
if {$wns < 0} {
    puts " TIMING FAILED: WNS = $wns ns - 100 MHz is NOT met; the board may"
    puts " compute wrong results. See $build_dir/timing_summary.txt"
} else {
    puts " Timing met: WNS = $wns ns @ 100 MHz"
}
puts "=============================================================="
