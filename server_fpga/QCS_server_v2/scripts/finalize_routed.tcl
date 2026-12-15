# Apply the final asynchronous first-stage CDC exceptions to an already-routed
# checkpoint, run timing/DRC signoff, and write the matching offline artifacts.
set root [file normalize [file join [file dirname [info script]] ..]]
set routed_dcp [file join $root build pci_native QCS_server_v2_pcie.runs impl_1 \
    qcs_server_v2_pcie_top_routed.dcp]
if {![file isfile $routed_dcp]} { error "Missing routed checkpoint: $routed_dcp" }
open_checkpoint $routed_dcp

# The three ack toggles are asynchronous first-stage synchronizers into AXI.
set_false_path -to [get_cells -hier -regexp {.*host_ack_meta_axi_reg}]
set_false_path -to [get_cells -hier -regexp {.*pattern_ack_meta_axi_reg}]
set_false_path -to [get_cells -hier -regexp {.*phase_ack_meta_axi_reg}]
update_timing

set report_dir [file join $root reports QCS_server_v2_pcie]
set artifact_dir [file join $root artifacts]
file mkdir $report_dir
report_timing_summary -check_timing_verbose -file [file join $report_dir timing_summary.rpt]
report_cdc -details -file [file join $report_dir cdc.rpt]
report_drc -file [file join $report_dir drc.rpt]
report_utilization -file [file join $report_dir utilization.rpt]
report_route_status -file [file join $report_dir route_status.rpt]

foreach {delay_type check} {max setup min hold} {
    set paths [get_timing_paths -quiet -delay_type $delay_type -max_paths 1]
    if {![llength $paths] || [get_property SLACK [lindex $paths 0]] < 0} {
        error "Missing or failing $check path after CDC exceptions"
    }
}
if {[llength [get_drc_violations -quiet -filter {SEVERITY == Error}]]} {
    error "DRC errors remain after routing"
}

set_property BITSTREAM.CONFIG.UNUSEDPIN Pullnone [current_design]
write_debug_probes -force [file join $artifact_dir QCS_server_v2.ltx]
write_bitstream -force [file join $artifact_dir QCS_server_v2.bit]
write_checkpoint -force [file join $artifact_dir QCS_server_v2_routed.dcp]
exit
