# Build the PCIe-controlled QCS_server_v2 image. This is an offline build and
# never opens Hardware Manager or programs a physical device.
set root [file normalize [file join [file dirname [info script]] ..]]
set part xcvu9p-flgb2104-2-e
set work_dir [file join $root build pci_native]
create_project -force QCS_server_v2_pcie $work_dir -part $part
set_property target_language Verilog [current_project]
set_property top_auto_set false [get_filesets sources_1]

# Import only the commissioned XDMA configuration. Its checked/generated IP
# cache is preserved alongside the isolated build preparation copy.
set xdma_xci [file join $root build integrated_project build \
    simplex_stage1_rxdiag_longwait.srcs sources_1 ip pcie_dma pcie_dma.xci]
if {![file isfile $xdma_xci]} { error "Missing preserved XDMA IP configuration: $xdma_xci" }
read_ip $xdma_xci
set xdma_ip [get_ips pcie_dma]

create_ip -name vio -vendor xilinx.com -library ip -version 3.0 -module_name server_pulse_vio
set_property -dict [list CONFIG.C_NUM_PROBE_IN {1} CONFIG.C_PROBE_IN0_WIDTH {128} \
    CONFIG.C_NUM_PROBE_OUT {1} CONFIG.C_PROBE_OUT0_WIDTH {32} \
    CONFIG.C_PROBE_OUT0_INIT_VAL {0x00000105}] [get_ips server_pulse_vio]

create_ip -name vio -vendor xilinx.com -library ip -version 3.0 -module_name node_timing_vio
set_property -dict [list CONFIG.C_NUM_PROBE_IN {1} CONFIG.C_PROBE_IN0_WIDTH {256} \
    CONFIG.C_NUM_PROBE_OUT {0}] [get_ips node_timing_vio]

create_ip -name vio -vendor xilinx.com -library ip -version 3.0 -module_name node_gty_diag_vio
set_property -dict [list CONFIG.C_NUM_PROBE_IN {6} CONFIG.C_NUM_PROBE_OUT {1} \
    CONFIG.C_PROBE_IN0_WIDTH {1} CONFIG.C_PROBE_IN1_WIDTH {1} \
    CONFIG.C_PROBE_IN2_WIDTH {1} CONFIG.C_PROBE_IN3_WIDTH {1} \
    CONFIG.C_PROBE_IN4_WIDTH {32} CONFIG.C_PROBE_IN5_WIDTH {2} \
    CONFIG.C_PROBE_OUT0_WIDTH {1} CONFIG.C_PROBE_OUT0_INIT_VAL {0x1}] [get_ips node_gty_diag_vio]

create_ip -name vio -vendor xilinx.com -library ip -version 3.0 -module_name node_pi_direct_vio
set_property -dict [list CONFIG.C_NUM_PROBE_IN {1} CONFIG.C_PROBE_IN0_WIDTH {12} \
    CONFIG.C_NUM_PROBE_OUT {1} CONFIG.C_PROBE_OUT0_WIDTH {8} \
    CONFIG.C_PROBE_OUT0_INIT_VAL {0x00}] [get_ips node_pi_direct_vio]

create_ip -name vio -vendor xilinx.com -library ip -version 3.0 -module_name node_pi_control_vio
set_property -dict [list CONFIG.C_NUM_PROBE_IN {1} CONFIG.C_PROBE_IN0_WIDTH {3} \
    CONFIG.C_NUM_PROBE_OUT {1} CONFIG.C_PROBE_OUT0_WIDTH {2} \
    CONFIG.C_PROBE_OUT0_INIT_VAL {0x0}] [get_ips node_pi_control_vio]

create_ip -name vio -vendor xilinx.com -library ip -version 3.0 -module_name node_pi_capture_vio
set_property -dict [list CONFIG.C_NUM_PROBE_IN {5} CONFIG.C_PROBE_IN0_WIDTH {2} \
    CONFIG.C_PROBE_IN1_WIDTH {208} CONFIG.C_PROBE_IN2_WIDTH {208} \
    CONFIG.C_PROBE_IN3_WIDTH {208} CONFIG.C_PROBE_IN4_WIDTH {208} \
    CONFIG.C_NUM_PROBE_OUT {1} CONFIG.C_PROBE_OUT0_WIDTH {1} \
    CONFIG.C_PROBE_OUT0_INIT_VAL {0x0}] [get_ips node_pi_capture_vio]

create_ip -name gtwizard_ultrascale -vendor xilinx.com -library ip -version 1.7 \
    -module_name qcs_raw_gty_tx_diag
set_property -dict [list CONFIG.GT_TYPE {GTY} CONFIG.GT_DIRECTION {BOTH} \
    CONFIG.CHANNEL_ENABLE {X1Y36} CONFIG.TX_LINE_RATE {25.78125} \
    CONFIG.TX_REFCLK_FREQUENCY {161.1328125} CONFIG.TX_PLL_TYPE {QPLL1} \
    CONFIG.TX_DATA_ENCODING {RAW} CONFIG.TX_USER_DATA_WIDTH {128} \
    CONFIG.TX_INT_DATA_WIDTH {64} CONFIG.TX_OUTCLK_SOURCE {TXOUTCLKPMA} \
    CONFIG.LOCATE_TX_USER_CLOCKING {CORE} CONFIG.FREERUN_FREQUENCY {200} \
    CONFIG.ENABLE_OPTIONAL_PORTS {qpll1lock_out txpippmen_in txpippmovrden_in txpippmpd_in txpippmsel_in txpippmstepsize_in txdiffctrl_in txmaincursor_in drpclk_in drpaddr_in drpen_in drpwe_in drpdi_in drpdo_out drprdy_out}] \
    [get_ips qcs_raw_gty_tx_diag]

foreach ip [concat $xdma_ip [get_ips {server_pulse_vio node_timing_vio node_gty_diag_vio node_pi_direct_vio node_pi_control_vio node_pi_capture_vio qcs_raw_gty_tx_diag}]] {
    generate_target all $ip
}

set rtl_files [list \
    [file join $root rtl qcs_server_v2_pcie_top.v] \
    [file join $root rtl pcie_qcs_control_bridge.v] \
    [file join $root rtl burst_i2c_legacy40.v] \
    [file join $root rtl raw_pattern_word.v] \
    [file join $root rtl txpi_direct_code.v] \
    [file join $root rtl txpi_phase_stepper.v] \
    [file join $root rtl txpi_phase_monitor.v] \
    [file join $root rtl timing_frequency_monitor.v] \
    [file join $root rtl server_pulse_output.v] \
    [file join $root rtl pulse_pattern.v]]
foreach f $rtl_files { if {![file isfile $f]} { error "Missing RTL source $f" } }
add_files -fileset sources_1 -norecurse $rtl_files
add_files -fileset constrs_1 -norecurse [file join $root constraints qcs_server_v2_pcie.xdc]
set_property top qcs_server_v2_pcie_top [get_filesets sources_1]
update_compile_order -fileset sources_1

# Use Vivado's project-managed synthesis and implementation runs. Calling
# synth_design directly after synth_ip can leave generated IP represented by
# black-box stubs in project mode.
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {![string match {*Complete*} [get_property STATUS [get_runs synth_1]]]} {
    error "Synthesis run failed: [get_property STATUS [get_runs synth_1]]"
}
open_run synth_1
launch_runs impl_1 -to_step route_design -jobs 4
wait_on_run impl_1
if {![string match {*Complete*} [get_property STATUS [get_runs impl_1]]]} {
    error "Implementation run failed: [get_property STATUS [get_runs impl_1]]"
}
open_run impl_1

set artifact_dir [file join $root artifacts]
set report_dir [file join $root reports QCS_server_v2_pcie]
file mkdir $artifact_dir
file mkdir $report_dir
report_timing_summary -check_timing_verbose -file [file join $report_dir timing_summary.rpt]
report_cdc -details -file [file join $report_dir cdc.rpt]
report_drc -file [file join $report_dir drc.rpt]
report_methodology -file [file join $report_dir methodology.rpt]
report_clock_utilization -file [file join $report_dir clocks.rpt]
report_utilization -file [file join $report_dir utilization.rpt]
report_bus_skew -file [file join $report_dir bus_skew.rpt]
report_route_status -file [file join $report_dir route_status.rpt]

foreach {delay_type check} {max setup min hold} {
    set paths [get_timing_paths -quiet -delay_type $delay_type -max_paths 1]
    if {![llength $paths] || [get_property SLACK [lindex $paths 0]] < 0} {
        error "Missing or failing $check path; inspect reports/QCS_server_v2_pcie"
    }
}
if {[llength [get_drc_violations -quiet -filter {SEVERITY == Error}]]} {
    error "DRC errors remain; inspect reports/QCS_server_v2_pcie/drc.rpt"
}
set_property BITSTREAM.CONFIG.UNUSEDPIN Pullnone [current_design]
write_debug_probes -force [file join $artifact_dir QCS_server_v2.ltx]
write_bitstream -force [file join $artifact_dir QCS_server_v2.bit]
write_checkpoint -force [file join $artifact_dir QCS_server_v2_routed.dcp]
close_project
exit
