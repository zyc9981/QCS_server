# HTG-930 motherboard: U31 fixed 200 MHz management/reference clock.
set_property PACKAGE_PIN BA34 [get_ports init_clk_p]
set_property PACKAGE_PIN BB34 [get_ports init_clk_n]
set_property IOSTANDARD DIFF_HSTL_I_12 [get_ports {init_clk_p init_clk_n}]
create_clock -name init_refclk -period 5.000 [get_ports init_clk_p]
# GTY reset-done status is asynchronous to the management clock. It is
# synchronized by tx_done_meta/tx_done_sync in node_clock_v2_top; exempt only
# the input path to the first synchronizer stage from ordinary timing analysis.
set_false_path -to [get_pins -hier -regexp {.*tx_done_meta_reg/D}]
# U24 OUT9, AC-coupled via C184/C185, external R332 termination and bias.
set_property PACKAGE_PIN H19 [get_ports timing_clk_p]
set_property PACKAGE_PIN H18 [get_ports timing_clk_n]
set_property IOSTANDARD LVDS [get_ports {timing_clk_p timing_clk_n}]
set_property DIFF_TERM_ADV TERM_NONE [get_ports {timing_clk_p timing_clk_n}]
set_property EQUALIZATION EQ_NONE [get_ports {timing_clk_p timing_clk_n}]
create_clock -name u24_out9 -period 99.980 [get_ports timing_clk_p]
set_property PACKAGE_PIN A13 [get_ports mgmt_scl]
set_property PACKAGE_PIN D14 [get_ports mgmt_sda]
set_property PACKAGE_PIN A14 [get_ports mgmt_reset_gate]
set_property IOSTANDARD LVCMOS18 [get_ports {mgmt_scl mgmt_sda mgmt_reset_gate}]
set_property DRIVE 4 [get_ports {mgmt_scl mgmt_sda mgmt_reset_gate}]
set_property SLEW SLOW [get_ports {mgmt_scl mgmt_sda mgmt_reset_gate}]
set_false_path -from [get_ports {mgmt_scl mgmt_sda}] -to [get_cells -hier -regexp {.*bus_meta_reg.*}]
set_false_path -to [get_ports {mgmt_scl mgmt_sda mgmt_reset_gate}]
set gray_q [get_cells -hier -regexp {.*meter/timing_gray_reg\[[0-9]+\]}]
set gray_d [get_cells -hier -regexp {.*meter/gray_meta_reg\[[0-9]+\]}]
set_max_delay -datapath_only 5.000 -from $gray_q -to $gray_d
set_bus_skew 5.000 -from $gray_q -to $gray_d
set_property PACKAGE_PIN BB16 [get_ports j17_clock_out]
set_property IOSTANDARD LVCMOS18 [get_ports j17_clock_out]
set_property DRIVE 4 [get_ports j17_clock_out]
set_property SLEW SLOW [get_ports j17_clock_out]
create_generated_clock -name j17_clock -source [get_ports timing_clk_p] -divide_by 1 [get_ports j17_clock_out]

# HTG-930 Rev. 1.0 schematic: CP2103 TXD drives BE28 (FPGA RX).
# CP2103 RXD receives from BD28 (FPGA TX). CP2103 VIO and bank 65 VCCO are 1.8 V.
set_property PACKAGE_PIN BE28 [get_ports uart_rxd]
set_property PACKAGE_PIN BD28 [get_ports uart_txd]
set_property IOSTANDARD LVCMOS18 [get_ports {uart_rxd uart_txd}]
set_property SLEW SLOW [get_ports uart_txd]
set_property DRIVE 4 [get_ports uart_txd]
set_false_path -from [get_ports uart_rxd] -to [get_cells -hier -regexp {.*rx_sync_reg\[0\].*}]
