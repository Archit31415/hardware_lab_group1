# ============================================================================
# program.tcl - load a bitstream into the Nexys A7 over USB-JTAG (volatile:
# lost on power-off). Run from the repository root:
#
#   vivado -mode batch -source fpga/program.tcl [-tclargs <file.bit>]
#
# Default bitstream: fpga/out/rv32im_soc_top.bit (written by fpga/build.tcl).
# ============================================================================
set bit [file normalize fpga/out/rv32im_soc_top.bit]
if {[llength $argv] >= 1} {
    set bit [file normalize [lindex $argv 0]]
}
if {![file exists $bit]} {
    puts "ERROR: bitstream not found: $bit"
    exit 1
}

open_hw_manager
connect_hw_server -allow_non_jtag
set targets [get_hw_targets]
if {[llength $targets] == 0} {
    puts "ERROR: no JTAG target found. Is the board plugged into the PROG/UART port and switched on?"
    exit 1
}
current_hw_target [lindex $targets 0]
open_hw_target

set dev [lindex [get_hw_devices xc7a100t*] 0]
if {$dev eq ""} {
    puts "ERROR: no xc7a100t on the JTAG chain (found: [get_hw_devices])"
    exit 1
}
current_hw_device $dev
set_property PROGRAM.FILE $bit $dev
program_hw_devices $dev
refresh_hw_device $dev
puts "Programmed $dev with $bit"

close_hw_target
disconnect_hw_server
close_hw_manager
