# Explicit volatile programming of the SERVER, only when invoked separately.
set root [file normalize [file join [file dirname [info script]] ..]]
set bit [file join $root artifacts QCS_server_v1.bit]
set ltx [file join $root artifacts QCS_server_v1.ltx]
foreach path [list $bit $ltx] {if {![file isfile $path]} {error "Missing artifact: $path"}}
set server TCP:localhost:3121
set target *210249AE83E1*
if {[llength $argv] > 0} {set target [lindex $argv 0]}
if {[llength $argv] > 1} {set server [lindex $argv 1]}
open_hw_manager
connect_hw_server -url $server
set matches [get_hw_targets -quiet $target]
if {[llength $matches] != 1} {error "Select exactly one SERVER JTAG target"}
open_hw_target [lindex $matches 0]
set devices [get_hw_devices -quiet -filter {PART =~ *xcvu9p*}]
if {[llength $devices] != 1} {error "Expected exactly one VU9P"}
set dev [lindex $devices 0]
current_hw_device $dev
set_property PROGRAM.FILE $bit $dev
set_property PROBES.FILE $ltx $dev
program_hw_devices $dev
refresh_hw_device -update_hw_probes true $dev
puts "QCS_SERVER_PROGRAMMED=$bit"
close_hw_target
close_hw_manager
exit
