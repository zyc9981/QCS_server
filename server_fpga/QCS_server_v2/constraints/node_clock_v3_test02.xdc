# Only the intentional phase sampler and the first lock synchronizer are
# asynchronous. Leave the settling registers and snapshot logic timed.
set_false_path -to [get_pins -hier -regexp {.*phase_monitor/tap_sample_reg\[[0-9]+\]/D$}]
set_false_path -to [get_pins -hier -regexp {.*phase_monitor/lock_sync_reg\[0\]/D$}]
