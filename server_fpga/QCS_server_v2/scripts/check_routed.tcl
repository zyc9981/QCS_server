set root [file normalize [file join [file dirname [info script]] ..]]
open_checkpoint [file join $root artifacts QCS_server_v2_routed.dcp]
set report_dir [file join $root reports QCS_server_v2_pcie]
file mkdir $report_dir
report_bus_skew -file [file join $report_dir bus_skew.rpt]
report_route_status -file [file join $report_dir route_status.rpt]
foreach {port expected} {sys_clk_p AT11 sys_clk_n AT10 pci_exp_rxp AF2 pci_exp_txp AF7 gty_txp AE9 gty_txn AE8 gty_refclk_p AD11 gty_refclk_n AD10 j17_clock_out BB16 j17_pulse_out BC19} {
    set actual [get_property PACKAGE_PIN [get_ports $port]]
    if {$actual ne $expected} {error "$port expected $expected, got $actual"}
}
if {[llength [get_ports -quiet uart_rxd]] || [llength [get_ports -quiet uart_txd]]} {
    error "UART ports are unexpectedly present in the PCIe image"
}
set channels [get_cells -hier -filter {REF_NAME == GTYE4_CHANNEL}]
if {[llength $channels] != 1} {error "Expected exactly one raw GTY channel"}
puts "GTY_SITES=[get_sites -of_objects $channels]"
if {[get_property LOC $channels] ne "GTYE4_CHANNEL_X1Y36"} {error "Unexpected GTY lane location"}
if {[llength [get_cells -hier -filter {REF_NAME =~ *aurora*}]]} {error "Aurora core present"}
if {![llength [get_cells -hier -filter {REF_NAME =~ *xdma*}]]} {error "XDMA/PCIe control core missing"}
puts "PCIE_PINS_AND_GTY_OK"
exit
