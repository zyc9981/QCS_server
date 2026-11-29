set root [file normalize [file join [file dirname [info script]] ..]]
file mkdir [file join $root reports]
open_checkpoint /home/zyc/QCS/QCS_integrated_controller/FPGA_HH_QSFP/clock_circuit_audit_20261101/commissioning/u24_clock_control_j17_output/integrated_project/build/simplex_stage1_rxdiag_longwait.runs/pcie_control_impl/hh_qsfp_top_routed.dcp
set report [open [file join $root reports pin_preflight.txt] w]
foreach ball {BC19 BB16 H19 H18} {
    set pin [get_package_pins $ball]
    puts $report "PIN=$ball"
    foreach property {PIN_FUNC BANK SITE IS_BONDED IS_GENERAL_PURPOSE} {
        if {[lsearch -exact [list_property $pin] $property] >= 0} {
            puts $report "$property=[get_property $property $pin]"
        }
    }
    puts $report "SITES=[get_sites -of_objects $pin]"
}
close $report
close_design
exit
