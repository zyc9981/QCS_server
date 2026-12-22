# HTG-930 VU9P PCIe Gen3 x1 link used by the existing server XDMA image.
set_property IOSTANDARD LVCMOS18 [get_ports sys_rst_n]
set_property PULLUP true [get_ports sys_rst_n]
set_property LOC [get_package_pins -filter {PIN_FUNC == IO_T3U_N12_PERSTN0_65}] [get_ports sys_rst_n]
set_property PACKAGE_PIN AT11 [get_ports sys_clk_p]
set_property PACKAGE_PIN AT10 [get_ports sys_clk_n]
set_property PACKAGE_PIN AF2 [get_ports pci_exp_rxp]
set_property PACKAGE_PIN AF7 [get_ports pci_exp_txp]
create_clock -name pcie_refclk -period 10.000 [get_ports sys_clk_p]
set_false_path -from [get_ports sys_rst_n]

# U31 management clock and existing U24 OUT9/J17 timing clock.
set_property PACKAGE_PIN BA34 [get_ports init_clk_p]
set_property PACKAGE_PIN BB34 [get_ports init_clk_n]
set_property IOSTANDARD DIFF_HSTL_I_12 [get_ports {init_clk_p init_clk_n}]
create_clock -name init_refclk -period 5.000 [get_ports init_clk_p]
set_property PACKAGE_PIN H19 [get_ports timing_clk_p]
set_property PACKAGE_PIN H18 [get_ports timing_clk_n]
set_property IOSTANDARD LVDS [get_ports {timing_clk_p timing_clk_n}]
create_clock -name u24_out9 -period 99.980 [get_ports timing_clk_p]

# U41 OUT1 reference and raw GTY output J7 TX1 (GTY228 lane 0).
set_property PACKAGE_PIN AD11 [get_ports gty_refclk_p]
set_property PACKAGE_PIN AD10 [get_ports gty_refclk_n]
create_clock -name gty228_refclk -period 6.206060606 [get_ports gty_refclk_p]
set_property PACKAGE_PIN AE9 [get_ports gty_txp]
set_property PACKAGE_PIN AE8 [get_ports gty_txn]

# Existing J17 sync/pump outputs retained from the v1 server project.
set_property PACKAGE_PIN BB16 [get_ports j17_clock_out]
set_property IOSTANDARD LVCMOS18 [get_ports j17_clock_out]
set_property DRIVE 4 [get_ports j17_clock_out]
set_property SLEW SLOW [get_ports j17_clock_out]
create_generated_clock -name j17_clock -source [get_ports timing_clk_p] -divide_by 1 [get_ports j17_clock_out]
set_property PACKAGE_PIN BC19 [get_ports j17_pulse_out]
set_property IOSTANDARD LVCMOS18 [get_ports j17_pulse_out]
set_property DRIVE 8 [get_ports j17_pulse_out]
set_property SLEW FAST [get_ports j17_pulse_out]

# Existing motherboard/extension management bus routing and QSFP select pins.
set_property PACKAGE_PIN A13 [get_ports mgmt_scl]
set_property PACKAGE_PIN D14 [get_ports mgmt_sda]
set_property PACKAGE_PIN A14 [get_ports mgmt_reset_gate]
set_property PACKAGE_PIN E20 [get_ports qsfp3_select_n]
set_property PACKAGE_PIN D20 [get_ports qsfp4_select_n]
set_property IOSTANDARD LVCMOS18 [get_ports {mgmt_scl mgmt_sda mgmt_reset_gate qsfp3_select_n qsfp4_select_n}]
set_property DRIVE 4 [get_ports {mgmt_scl mgmt_sda mgmt_reset_gate qsfp3_select_n qsfp4_select_n}]
set_property SLEW SLOW [get_ports {mgmt_scl mgmt_sda mgmt_reset_gate qsfp3_select_n qsfp4_select_n}]
set_false_path -from [get_ports {mgmt_scl mgmt_sda}] -to [get_cells -hier -regexp {.*mgmt_meta_reg.*}]
set_false_path -to [get_ports {mgmt_scl mgmt_sda mgmt_reset_gate}]

# Explicit asynchronous synchronizers and stable-data mailbox paths.
set_false_path -to [get_cells -hier -regexp {.*(pattern_req_meta|phase_req_meta|driver_req_meta|host_ack_meta_axi|pattern_ack_meta_axi|phase_ack_meta_axi|driver_ack_meta_axi|driver_reject_meta_axi|driver_ready_meta_axi)_reg\[0\].*}]
set_false_path -to [get_cells -hier -regexp {.*(req_sync|ack_sync|phase_ack_sync|direct_override_tx|direct_override_return)_reg\[0\].*}]
# These are asynchronous status/toggle crossings into the management domain.
# Exempt only the first synchronizer stage; stage-to-stage timing remains timed.
set_false_path -to [get_cells -hier -regexp {.*txclk_hb_meta_reg}]
set_false_path -to [get_cells -hier -regexp {.*refclk_odiv2_toggle_meta_reg}]
set_false_path -to [get_cells -hier -regexp {.*refclk_hb_meta_reg}]
set_false_path -to [get_cells -hier -regexp {.*tx_done_meta_reg}]
set_false_path -to [get_cells -hier -regexp {.*tx_active_sync_reg\[0\]}]
set_false_path -to [get_cells -hier -regexp {.*phase_error_sync_reg\[0\]}]
# The 39-bit U24 command is a stable bundled-data mailbox: host writes the
# fields before toggling start and holds them until the completion toggle.
set_false_path -to [get_cells -hier -regexp {.*cmd_meta_reg\[[0-9]+\]}]
set_false_path -to [get_cells -hier -regexp {.*(start_meta_reg|lock_meta_reg|vio_req_meta_reg)}]
# PI status is synchronized into AXI; the status snapshot is bundled data held
# stable until the separately synchronized completion toggle is observed.
set_false_path -to [get_cells -hier -regexp {.*pi_status_meta_axi_reg\[[0-9]+\]}]
set_false_path -to [get_cells -hier -regexp {.*status_snapshot_axi_reg\[[0-9]+\]}]
set_false_path -to [get_cells -hier -regexp {.*(host_lock_meta_axi|host_busy_meta_axi|host_fault_meta_axi)_reg}]
# Single-bit handshake synchronizers have no [0] suffix in Vivado's cell name.
set_false_path -to [get_cells -hier -regexp {.*(host_ack_meta_axi|pattern_ack_meta_axi|phase_ack_meta_axi|driver_ack_meta_axi|driver_reject_meta_axi|driver_ready_meta_axi)_reg}]
# This intentional stroboscopic sampler captures an asynchronous phase edge;
# a second sample stage filters metastability before VIO readout.
set_false_path -to [get_pins -hier -regexp {.*phase_monitor/tap_sample_reg\[[0-9]+\]/D$}]
set_false_path -to [get_pins -hier -regexp {.*phase_monitor/lock_sync_reg\[0\]/D$}]
set_max_delay -datapath_only 5.000 \
    -from [get_cells -hier -regexp {.*(pattern_low_axi|pattern_high_axi|phase_code_axi)_reg\[[0-9]+\].*}] \
    -to [get_cells -hier -regexp {.*(pattern_low_meta|pattern_high_meta|phase_code_meta)_reg\[[0-9]+\].*}]
set_bus_skew 3.000 \
    -from [get_cells -hier -regexp {.*(pattern_low_axi|pattern_high_axi|phase_code_axi)_reg\[[0-9]+\].*}] \
    -to [get_cells -hier -regexp {.*(pattern_low_meta|pattern_high_meta|phase_code_meta)_reg\[[0-9]+\].*}]
set_max_delay -datapath_only 5.000 \
    -from [get_cells -hier -regexp {.*driver_config_axi_reg\[[0-9]+\].*}] \
    -to [get_cells -hier -regexp {.*driver_config_meta_reg\[[0-9]+\].*}]
set_bus_skew 3.000 \
    -from [get_cells -hier -regexp {.*driver_config_axi_reg\[[0-9]+\].*}] \
    -to [get_cells -hier -regexp {.*driver_config_meta_reg\[[0-9]+\].*}]
set_max_delay -datapath_only 5.000 \
    -from [get_cells -hier -regexp {.*(pattern_hold_low|pattern_hold_high)_reg\[[0-9]+\].*}] \
    -to [get_cells -hier -regexp {.*(tx_config_low|tx_config_high)_reg\[[0-9]+\].*}]
set_bus_skew 2.000 \
    -from [get_cells -hier -regexp {.*(pattern_hold_low|pattern_hold_high)_reg\[[0-9]+\].*}] \
    -to [get_cells -hier -regexp {.*(tx_config_low|tx_config_high)_reg\[[0-9]+\].*}]
set_max_delay -datapath_only 5.000 \
    -from [get_cells -hier -regexp {.*driver_hold_(diffctrl|maincursor)_reg\[[0-9]+\].*}] \
    -to [get_cells -hier -regexp {.*tx_driver_(diffctrl|maincursor)_reg\[[0-9]+\].*}]
set_bus_skew 2.000 \
    -from [get_cells -hier -regexp {.*driver_hold_(diffctrl|maincursor)_reg\[[0-9]+\].*}] \
    -to [get_cells -hier -regexp {.*tx_driver_(diffctrl|maincursor)_reg\[[0-9]+\].*}]
set_max_delay -datapath_only 5.000 \
    -from [get_cells -hier -regexp {.*driver_applied_config_init_reg\[[0-9]+\].*}] \
    -to [get_cells -hier -regexp {.*driver_applied_meta_axi_reg\[[0-9]+\].*}]
set_bus_skew 3.000 \
    -from [get_cells -hier -regexp {.*driver_applied_config_init_reg\[[0-9]+\].*}] \
    -to [get_cells -hier -regexp {.*driver_applied_meta_axi_reg\[[0-9]+\].*}]

# Bounded Gray counter crossing from the timing input into the management
# clock. Do not use broad asynchronous clock groups: they mask these bounds.
set timing_gray_q [get_cells -hier -regexp {.*meter/timing_gray_reg\[[0-9]+\]}]
set timing_gray_d [get_cells -hier -regexp {.*meter/gray_meta_reg\[[0-9]+\]}]
set_max_delay -datapath_only 5.000 -from $timing_gray_q -to $timing_gray_d
set_bus_skew 5.000 -from $timing_gray_q -to $timing_gray_d

# J17 pulse command/status are stable bundled-data mailboxes. Constrain their
# bus skew and delay to the first receiving stages while leaving internal
# serializer setup/hold checks active.
set pulse_cmd_q [all_registers -clock [get_clocks init_refclk]]
set pulse_cmd_d [get_cells -hier -regexp {.*pulse_output/cmd_meta_reg\[[0-9]+\]}]
set pulse_status_q [all_registers -clock [get_clocks -of_objects [get_pins pulse_output/word_clock_buffer/O]]]
set pulse_status_d [get_cells -hier -regexp {.*pulse_output/status_meta_reg\[[0-9]+\]}]
set_max_delay -datapath_only 5.000 -from $pulse_cmd_q -to $pulse_cmd_d
set_bus_skew 3.000 -from $pulse_cmd_q -to $pulse_cmd_d
set_max_delay -datapath_only 5.000 -from $pulse_status_q -to $pulse_status_d
set_bus_skew 3.000 -from $pulse_status_q -to $pulse_status_d
set_false_path -to [get_cells -hier -regexp {.*pulse_output/(lock_sync|ready_sync)_reg\[0\]}]
