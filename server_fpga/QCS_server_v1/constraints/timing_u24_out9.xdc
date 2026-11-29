# CONDITIONAL ELECTRICAL PROFILE: bank 71 VCCO must be confirmed 1.8 V.
# U24 VDDO9=3.3 V; C184/C185 AC couple to bank-71 receiver bias.
set_property PACKAGE_PIN H19 [get_ports timing_clk_p]
set_property PACKAGE_PIN H18 [get_ports timing_clk_n]
set_property IOSTANDARD LVDS [get_ports {timing_clk_p timing_clk_n}]
set_property DIFF_TERM_ADV TERM_NONE [get_ports {timing_clk_p timing_clk_n}]
# U24 OUT9 has schematic R332=100 ohm external differential termination.
# R352/R353 and R354/R355 bias the input legs to VADJ_FMC_A / 2.
# Avoid adding an internal 100-ohm load in parallel.
set_property EQUALIZATION EQ_NONE [get_ports {timing_clk_p timing_clk_n}]
# QCS_server_v1 requires the commissioned 10 MHz OUT9 plan. The pulse
# multiplier stays in reset at startup's 20 MHz plan (passive-meter guard).
# Model the fastest 10 MHz source at +200 ppm; this is not calibration.
create_clock -name timing_u24_out9 -period 99.980 [get_ports timing_clk_p]
# Gray transfer only; no broad asynchronous groups (would override max delay).
# All timing-domain output goes to the first synchronizer stage.
set gray_q [get_cells -hier -regexp {.*timing_diag/meter/timing_gray_reg\[[0-9]+\]}]
set gray_d [get_cells -hier -regexp {.*timing_diag/meter/gray_meta_reg\[[0-9]+\]}]
# Endpoint-count assertion runs in scripts/check_cdc_endpoints.tcl (run hook).
set_max_delay -datapath_only 5.000 -from $gray_q -to $gray_d
set_bus_skew 5.000 -from $gray_q -to $gray_d
# J17 pin 1 is USER_IO1 (FPGA BB16, bank 67); pin 2 is ground (HTG-930
# schematic sheet 37). Bank 67 is powered by VADJ_FMC_C. User reports P6,
# identified as VADJ_FMC_C, measures 1.8 V; this satisfies LVCMOS18's nominal
# rail precondition. J17's 1.2 V idle reading is a pulled-up signal node, not
# the bank rail. Verify output waveform and loading before connecting equipment.
# The board has a 10-kohm pull-up on USER_IO1 to VADJ_FMC_C. Use a high-Z
# Time Tagger input or an external buffer; do not apply a 50-ohm load directly
# to this FPGA output without verifying its drive capability.
set_property PACKAGE_PIN BB16 [get_ports j17_clock_out]
set_property IOSTANDARD LVCMOS18 [get_ports j17_clock_out]
set_property DRIVE 4 [get_ports j17_clock_out]
set_property SLEW SLOW [get_ports j17_clock_out]
create_generated_clock -name out9_j17_clock \
    -source [get_ports timing_clk_p] -divide_by 1 [get_ports j17_clock_out]
# Do not add CLOCK_DEDICATED_ROUTE FALSE.
