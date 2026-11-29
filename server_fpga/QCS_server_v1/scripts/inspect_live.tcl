# Read-only inspection of the server before/after programming.
lassign $argv probes
open_hw_manager
connect_hw_server -url TCP:localhost:3121
set matches [get_hw_targets -quiet *210249AE83E1*]
if {[llength $matches] != 1} {error "Expected exactly one server FPGA target"}
open_hw_target [lindex $matches 0]
set devices [get_hw_devices -quiet -filter {PART =~ *xcvu9p*}]
if {[llength $devices] != 1} {error "Expected exactly one VU9P"}
set dev [lindex $devices 0]
current_hw_device $dev
puts "SERVER_TARGET=[get_property NAME [current_hw_target]]"
puts "SERVER_PART=[get_property PART $dev]"
puts "SERVER_PROGRAM_FILE=[get_property PROGRAM.FILE $dev]"
set_property PROBES.FILE $probes $dev
refresh_hw_device -update_hw_probes true $dev
foreach suffix {timing_status startup_status mgmt_status pulse_status} {
    set found [get_hw_probes -quiet -filter "NAME =~ *$suffix"]
    if {[llength $found] == 1} {
        set probe [lindex $found 0]
        set vio [get_hw_vios [get_property HW_VIO $probe]]
        set_property INPUT_VALUE_RADIX HEX $probe
        refresh_hw_vio $vio
        puts "SERVER_PROBE_$suffix=[get_property INPUT_VALUE $probe]"
    }
}
close_hw_target
close_hw_manager
exit
