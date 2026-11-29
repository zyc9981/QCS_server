# Independent final routed-checkpoint review with the current pulse constraints.
set root [file normalize [file join [file dirname [info script]] ..]]
set run [file join $root build integrated_project build simplex_stage1_rxdiag_longwait.runs server_v1_impl]
open_checkpoint [file join $run hh_qsfp_top_routed.dcp]
source [file join $root constraints pulse_output.xdc]
set reports [file join $root reports]
report_timing_summary -delay_type min_max -report_unconstrained -file [file join $reports timing_summary.rpt]
report_drc -file [file join $reports drc.rpt]
report_io -file [file join $reports io.rpt]
report_clocks -file [file join $reports clocks.rpt]
report_clock_utilization -file [file join $reports clock_utilization.rpt]
report_cdc -details -file [file join $reports cdc.rpt]
set stream [open [file join $reports cdc.rpt] r]
set cdc_text [read $stream]
close $stream
if {[regexp -line {^.*Critical.*pulse_output.*$} $cdc_text]} {
    error "New pulse branch has a critical CDC finding"
}
set bus_report [report_bus_skew -return_string]
set stream [open [file join $reports bus_skew.rpt] w]
puts $stream $bus_report
close $stream
if {[regexp {VIOLATED} $bus_report]} {error "Bus skew requirement failed"}
set setup [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
set hold [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
if {$setup < 0 || $hold < 0} {error "Timing failed: setup=$setup hold=$hold"}
foreach {port ball} {j17_clock_out BB16 j17_pulse_out BC19} {
    if {[get_property PACKAGE_PIN [get_ports $port]] ne $ball} {error "Incorrect $port pin"}
}
set output [file join $root artifacts]
file mkdir $output
write_debug_probes -force [file join $output QCS_server_v1.ltx]
write_checkpoint -force [file join $output QCS_server_v1_routed.dcp]
write_bitstream -force [file join $output QCS_server_v1.bit]
puts "QCS_SERVER_V1_REVIEWED: WNS=$setup WHS=$hold"
close_design
exit
