# Offline only: this script never opens a hardware manager or writes a board.
set root [file normalize [file join [file dirname [info script]] ..]]
set project [file join $root build integrated_project build simplex_stage1_rxdiag_longwait.xpr]
open_project $project
set_property top hh_qsfp_top [get_filesets sources_1]
foreach name {pulse_pattern.v server_pulse_output.v} {
    set path [file join $root rtl $name]
    if {[llength [get_files -quiet $path]] == 0} {add_files -norecurse $path}
}
set path [file join $root constraints pulse_output.xdc]
if {[llength [get_files -quiet $path]] == 0} {add_files -fileset constrs_1 $path}
set_property PROCESSING_ORDER LATE [get_files $path]
set_property USED_IN_SYNTHESIS false [get_files $path]
if {[llength [get_ips -quiet server_pulse_vio]] == 0} {
    create_ip -name vio -vendor xilinx.com -library ip -version 3.0 -module_name server_pulse_vio
    set_property -dict [list CONFIG.C_NUM_PROBE_IN {1} CONFIG.C_PROBE_IN0_WIDTH {128} \
        CONFIG.C_NUM_PROBE_OUT {1} CONFIG.C_PROBE_OUT0_WIDTH {32} \
        CONFIG.C_PROBE_OUT0_INIT_VAL {0x00000105}] [get_ips server_pulse_vio]
    generate_target all [get_ips server_pulse_vio]
    create_ip_run [get_ips server_pulse_vio]
}
update_compile_order -fileset sources_1
set jobs {}
foreach run [get_runs -quiet *_synth_1] {
    if {![string match {*Complete*} [get_property STATUS $run]]} {lappend jobs $run}
}
if {[llength $jobs]} {
    launch_runs $jobs -jobs 4
    foreach run $jobs {
        wait_on_run $run
        if {![string match {*Complete*} [get_property STATUS $run]]} {error "IP failed: $run"}
    }
}
set implementation_only [expr {[lsearch -exact $argv --impl-only] >= 0}]
set reset_names {server_v1_impl}
if {!$implementation_only} {lappend reset_names server_v1_synth}
foreach name $reset_names {
    if {[llength [get_runs -quiet $name]]} {delete_runs [get_runs $name]}
}
if {!$implementation_only} {
    set synth [create_run server_v1_synth -flow {Vivado Synthesis 2025} -constrset constrs_1 -srcset sources_1]
    set_property STEPS.SYNTH_DESIGN.ARGS.FLATTEN_HIERARCHY none $synth
    launch_runs $synth -jobs 4
    wait_on_run $synth
} else {set synth [get_runs server_v1_synth]}
if {![string match {*Complete*} [get_property STATUS $synth]]} {error "Synthesis failed"}
set impl [create_run server_v1_impl -parent_run server_v1_synth -flow {Vivado Implementation 2025} -constrset constrs_1]
set previous [file join $root artifacts QCS_server_v1_routed.dcp]
if {[file isfile $previous]} {set_property INCREMENTAL_CHECKPOINT $previous $impl}
launch_runs $impl -to_step write_bitstream -jobs 4
wait_on_run $impl
if {![string match {*Complete*} [get_property STATUS $impl]]} {error "Implementation failed"}
open_run $impl
set reports [file join $root reports]
file mkdir $reports
report_timing_summary -delay_type min_max -report_unconstrained -file [file join $reports timing_summary.rpt]
report_drc -file [file join $reports drc.rpt]
report_io -file [file join $reports io.rpt]
report_clocks -file [file join $reports clocks.rpt]
report_clock_utilization -file [file join $reports clock_utilization.rpt]
report_cdc -details -file [file join $reports cdc.rpt]
report_bus_skew -file [file join $reports bus_skew.rpt]
foreach {port ball} {j17_clock_out BB16 j17_pulse_out BC19} {
    if {[get_property PACKAGE_PIN [get_ports $port]] ne $ball} {error "Wrong $port pin"}
}
if {[llength [get_cells -hier -filter {REF_NAME == OSERDESE3}]] < 2} {error "Missing serializer/clock forwarder"}
if {[llength [get_cells -hier -filter {REF_NAME == PCIE40E4}]] == 0} {error "PCIe core missing"}
if {[get_property SLACK [get_timing_paths -delay_type max -max_paths 1]] < 0} {error "Setup timing failed"}
if {[get_property SLACK [get_timing_paths -delay_type min -max_paths 1]] < 0} {error "Hold timing failed"}
set output [file join $root artifacts]
file mkdir $output
set dir [get_property DIRECTORY $impl]
file copy -force [file join $dir hh_qsfp_top.bit] [file join $output QCS_server_v1.bit]
write_debug_probes -force [file join $output QCS_server_v1.ltx]
write_checkpoint -force [file join $output QCS_server_v1_routed.dcp]
puts "QCS_SERVER_V1_BUILT=[file join $output QCS_server_v1.bit]"
close_project
exit
