# Attach to an already programmed server. Never programs a board.
lassign $argv probes server target operation multiplier bits enable
source [file join [file dirname [info script]] pulse_control_common.tcl]
open_hw_manager
connect_hw_server -url $server
set matches [get_hw_targets -quiet $target]
if {[llength $matches] != 1} {error "Select exactly one server FPGA target"}
open_hw_target [lindex $matches 0]
set devices [get_hw_devices -quiet -filter {PART =~ *xcvu9p*}]
if {[llength $devices] != 1} {error "Expected one VU9P on the selected target"}
set dev [lindex $devices 0]
current_hw_device $dev
set_property PROBES.FILE $probes $dev
refresh_hw_device -update_hw_probes true $dev
if {$operation eq "set"} {
    set value [qcs_pulse::configure $multiplier $bits $enable]
} elseif {$operation eq "status"} {
    set value [qcs_pulse::status]
} else {error "Unknown pulse operation"}
puts "QCS_PULSE_STATUS=[format %032llX $value]"
close_hw_target
close_hw_manager
exit
