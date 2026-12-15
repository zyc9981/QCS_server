# The IBUFDS_GTE4 ODIV2 output clocks the heartbeat and counter source toggle.
create_generated_clock -name gty228_refclk_monitor \
    -source [get_ports gty_refclk_p] -divide_by 2 \
    [get_pins refclk_monitor_buffer/O]

# These are asynchronous status crossings into init_clk. Each first-stage
# synchronizer is marked ASYNC_REG in RTL; subsequent stages are timed normally.
set_false_path -to [get_cells -hier -regexp {.*(refclk_hb_meta_reg|refclk_odiv2_toggle_meta_reg|txclk_hb_meta_reg|qpll1_lock_meta_reg).*}]

