# New v3 phase-command CDC synchronizers. The first stage in each two-flop
# synchronizer is intentionally asynchronous; subsequent stages remain timed.
set_false_path -to [get_cells -hier -regexp {.*phase_ack_sync_reg\[0\]$}]
set_false_path -to [get_cells -hier -regexp {.*phase_error_sync_reg\[0\]$}]
set_false_path -to [get_cells -hier -regexp {.*tx_active_sync_reg\[0\]$}]
set_false_path -to [get_cells -hier -regexp {.*request_sync_reg\[0\]$}]
set_false_path -to [get_cells -hier -regexp {.*ready_sync_reg\[0\]$}]

# The signed phase payload is held constant in the management domain until
# the matching acknowledgement returns, so it has a multi-cycle settling
# window after request_sync has captured the associated toggle.
set_false_path -from [get_cells -hier -regexp {.*phase_hold_reg\[[0-7]\]$}] \
    -to [get_cells -hier -regexp {.*phase_stepper/.*_reg\[[0-9]+\]$}]
