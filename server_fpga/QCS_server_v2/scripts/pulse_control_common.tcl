# Shared by the standalone pulse tool and the existing controller's bridge.
# These procedures only access the new pulse VIO; no Si5341/QSFP writes.
namespace eval qcs_pulse {}
proc qcs_pulse::attach {} {
    set pins [get_hw_probes -quiet -filter {NAME =~ *pulse_status}]
    set cmds [get_hw_probes -quiet -filter {NAME =~ *pulse_command}]
    if {[llength $pins] != 1 || [llength $cmds] != 1} {
        error "Pulse controls missing; load QCS_server_v2.bit with its matching .ltx"
    }
    set pin [lindex $pins 0]
    set cmd [lindex $cmds 0]
    set vio [get_hw_vios [get_property HW_VIO $pin]]
    set_property INPUT_VALUE_RADIX HEX $pin
    set_property OUTPUT_VALUE_RADIX HEX $cmd
    return [list $pin $cmd $vio]
}
proc qcs_pulse::status {} {
    lassign [qcs_pulse::attach] pin cmd vio
    refresh_hw_vio $vio
    set value [expr 0x[get_property INPUT_VALUE $pin]]
    if {($value >> 96) != 0x50554C31 || (($value >> 64) & 0xffffffff) != 120} {
        error "Pulse firmware signature/serializer ratio mismatch"
    }
    return $value
}
proc qcs_pulse::configure {multiplier bits enable} {
    if {![string is integer -strict $multiplier] || $multiplier ni {1 2 3 4 5 6 8 10 12}} {
        error "rep_multiplier must be one of 1,2,3,4,5,6,8,10,12"
    }
    if {![string is integer -strict $bits] || $bits < 1 || $bits >= 120/$multiplier} {
        error "pulse_bits must be >=1 and shorter than the selected period"
    }
    if {$enable ni {0 1}} {error "enable must be 0 or 1"}
    set before [qcs_pulse::status]
    if {$enable && ($before & 7) != 7} {
        error "Pulse clock is not ready: require a valid 10 MHz OUT9 and MMCM lock"
    }
    lassign [qcs_pulse::attach] pin cmd vio
    refresh_hw_vio -update_output_values $vio
    set old [expr 0x[get_property OUTPUT_VALUE $cmd]]
    if {(($old >> 17) & 1) != (($before >> 7) & 1) && ($before & 4)} {
        error "A previous pulse command is still pending"
    }
    set toggle [expr {1-(($before >> 7) & 1)}]
    set word [expr {$multiplier | ($bits << 8) | ($enable << 16) | ($toggle << 17)}]
    set_property OUTPUT_VALUE [format %08X $word] $cmd
    commit_hw_vio $vio
    set deadline [expr {[clock milliseconds]+3000}]
    while {[clock milliseconds] < $deadline} {
        set value [qcs_pulse::status]
        if {(($value >> 7) & 1) == $toggle && ($value & 4)} {
            if {(($value >> 32) & 255) != 0} {error "FPGA rejected pulse configuration"}
            if {(($value >> 56) & 255) != $multiplier ||
                (($value >> 48) & 255) != $bits || (($value >> 6) & 1) != $enable} {
                error "Pulse applied-value readback mismatch"
            }
            return $value
        }
        after 10
    }
    error "Pulse configuration acknowledgement timed out; inspect status before retrying"
}
