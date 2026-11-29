# J17 pin 15 USER_IO8=BC19 (bank 66), pin 16 GND.
# Bank 66 and the USER_IO pull-up use VADJ_FMC_C, nominally 1.8 V.
set_property PACKAGE_PIN BC19 [get_ports j17_pulse_out]
set_property IOSTANDARD LVCMOS18 [get_ports j17_pulse_out]
set_property DRIVE 8 [get_ports j17_pulse_out]
set_property SLEW FAST [get_ports j17_pulse_out]
# Bundled command held until ack, including its request-toggle bit.
set command_meta [get_cells -hier -regexp {.*pulse_output/cmd_meta_reg\[.*}]
set status_meta [get_cells -hier -regexp {.*pulse_output/status_meta_reg\[.*}]
set word_clock [get_clocks -of_objects [get_pins pulse_output/word_clock_buffer/O]]
set command_sources [all_registers -clock [get_clocks init_refclk]]
set status_sources [all_registers -clock $word_clock]
set_max_delay -datapath_only 5.000 -from $command_sources -to $command_meta
set_bus_skew 3.000 -from $command_sources -to $command_meta
set_max_delay -datapath_only 5.000 -from $status_sources -to $status_meta
set_bus_skew 3.000 -from $status_sources -to $status_meta
set_false_path -to [get_cells -hier -regexp {.*pulse_output/(lock_sync|ready_sync)_reg\[0\]}]
# This is an observed output, not an external synchronous data interface.
# Internal serializer setup/hold remains timed; no blanket clock exceptions.
