set_property PACKAGE_PIN AD11 [get_ports gty_refclk_p]
set_property PACKAGE_PIN AD10 [get_ports gty_refclk_n]
create_clock -name gty228_refclk -period 6.206060606 [get_ports gty_refclk_p]
set_property PACKAGE_PIN AE9 [get_ports gty_txp]
set_property PACKAGE_PIN AE8 [get_ports gty_txn]
# Bundled-data CDC: pattern counts are held stable from UART request until the
# TX user-clock domain applies them and returns its acknowledgement toggle.
set_false_path -from [get_cells -hier -regexp {.*pattern_req_toggle_reg$}] \
    -to [get_cells -hier -regexp {.*req_sync_reg\[0\]$}]
set_false_path -from [get_cells -hier -regexp {.*tx_ack_toggle_reg$}] \
    -to [get_cells -hier -regexp {.*ack_sync_reg\[0\]$}]
set_max_delay -datapath_only 5.000 \
    -from [get_cells -hier -regexp {.*pattern_hold_(low|high)_reg\[[0-9]+\]$}] \
    -to [get_cells -hier -regexp {.*tx_config_(low|high)_reg\[[0-9]+\]$}]
set_bus_skew 2.000 \
    -from [get_cells -hier -regexp {.*pattern_hold_(low|high)_reg\[[0-9]+\]$}] \
    -to [get_cells -hier -regexp {.*tx_config_(low|high)_reg\[[0-9]+\]$}]
