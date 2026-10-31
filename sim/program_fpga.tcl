# ============================================================================
# program_fpga.tcl - program the Nexys A7-100T over USB-JTAG (volatile: the
# configuration is lost at power-off). Invoked by `make program` in sim/:
#
#   vivado -mode batch -source program_fpga.tcl -tclargs [bitstream]
#
# [bitstream] defaults to build/rv32im_soc.bit next to this script.
# ============================================================================
set script_dir [file dirname [file normalize [info script]]]
set bit [file normalize [expr {[llength $argv] > 0 ? [lindex $argv 0] : "$script_dir/build/rv32im_soc.bit"}]]

if {![file exists $bit]} {
    puts "ERROR: $bit not found - run `make bitstream PROG=<program>` first"
    exit 1
}

open_hw_manager
connect_hw_server
if {[catch {open_hw_target} err]} {
    puts "ERROR: no JTAG target found ($err)"
    puts "       Is the board connected (PROG/UART micro-USB), powered on, and are the"
    puts "       Digilent cable drivers installed?"
    exit 1
}

set dev [lindex [get_hw_devices -quiet xc7a100t_0] 0]
if {$dev eq ""} {
    puts "ERROR: xc7a100t_0 not found on the JTAG chain (devices: [get_hw_devices -quiet])"
    exit 1
}
current_hw_device $dev
refresh_hw_device -update_hw_probes false $dev
set_property PROGRAM.FILE $bit $dev
set_property PROBES.FILE {} $dev
program_hw_devices $dev
refresh_hw_device $dev
puts "Programmed $dev with $bit"

close_hw_target
disconnect_hw_server
close_hw_manager
