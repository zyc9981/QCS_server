# Two independent two-stage synchronizers carry override and its acknowledgement.
set_false_path -to [get_pins -hier -regexp {.*direct_override_(tx|return)_reg\[0\]/D$}]
