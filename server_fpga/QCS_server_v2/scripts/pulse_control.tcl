# Attach to an already programmed QCS_server_v2 image; never programs hardware.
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
set_property FULL_PROBES.FILE $probes $dev
refresh_hw_device -update_hw_probes true $dev

if {$operation eq "status"} {
    set value [qcs_pulse::status]
} elseif {$operation eq "apply"} {
    # Keep the current output enable state while applying edited rate/width.
    set before [qcs_pulse::status]
    set enable [expr {($before >> 6) & 1}]
    set value [qcs_pulse::configure $multiplier $bits $enable]
} elseif {$operation eq "enable"} {
    set value [qcs_pulse::configure $multiplier $bits 1]
} elseif {$operation eq "disable"} {
    set value [qcs_pulse::configure $multiplier $bits 0]
} else {
    error "Unknown pulse operation '$operation'"
}

# Read-only GTY status from the same JTAG snapshot.
set gty_vios [get_hw_vios -quiet -of_objects $dev -filter {INSTANCE_NAME == diagnostic_probe}]
if {[llength $gty_vios] == 1} {
    set gty_vio [lindex $gty_vios 0]
    refresh_hw_vio $gty_vio
    foreach probe [get_hw_probes -quiet -of_objects $gty_vio] {
        if {[get_property TYPE $probe] eq "vio_input"} {
            puts "QCS_GTY_STATUS=[get_property NAME $probe]|[get_property INPUT_VALUE $probe]"
        }
    }
}
puts "QCS_PULSE_STATUS=[format %032llX $value]"
close_hw_target
close_hw_manager
exit
