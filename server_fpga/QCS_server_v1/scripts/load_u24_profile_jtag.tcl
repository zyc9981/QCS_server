# Load a ClockBuilder Pro Si5341 register script through the v1 management VIO.
# Run in Vivado Hardware Manager Tcl after programming the v1 image and loading
# its matching QCS_server_v1.ltx. This writes U24 through mux mask 0x02.
namespace eval qcs_u24_jtag {}

proc qcs_u24_jtag::find_probe {vio name} {
    if {![regexp {^probe_(in|out)([0-9]+)$} $name -> direction index]} {
        error "Invalid VIO port name '$name'"
    }
    set expected_type [expr {$direction eq "in" ? "vio_input" : "vio_output"}]
    set matches {}
    foreach probe [get_hw_probes -quiet -of_objects $vio] {
        set probe_type ""
        set probe_port ""
        catch {set probe_type [get_property TYPE $probe]}
        catch {set probe_port [get_property PROBE_PORT $probe]}
        if {$probe_type eq $expected_type && $probe_port eq $index} {
            lappend matches $probe
        }
    }
    if {[llength $matches] != 1} {
        error "Expected one VIO probe '$name'; found [llength $matches]"
    }
    return [lindex $matches 0]
}

proc qcs_u24_jtag::read_status {vio status_probe} {
    refresh_hw_vio $vio
    set raw [get_property INPUT_VALUE $status_probe]
    if {[catch {set value [expr {$raw}]}]} {
        error "Cannot parse management VIO status '$raw'"
    }
    return $value
}

proc qcs_u24_jtag::write_register {vio command_probe status_probe command_value} {
    # Preserve current VIO outputs, including the QSFP module-select output.
    refresh_hw_vio -update_output_values $vio
    set current [get_property OUTPUT_VALUE $command_probe]
    if {[catch {set current_value [expr {$current}]}]} {
        error "Cannot parse management VIO command '$current'"
    }
    set old_status [qcs_u24_jtag::read_status $vio $status_probe]
    set old_sequence [expr {($old_status >> 16) & 0xffff}]
    set request_toggle [expr {(($current_value >> 31) & 1) ^ 1}]
    # Clear only the request-toggle bit. The command's data byte is in [39:32],
    # so masking with 0x7fffffff would silently erase the profile value.
    set command_value [expr {($command_value & ~0x80000000) | ($request_toggle << 31)}]

    # Vivado's 40-bit VIO OUTPUT_VALUE expects exactly 10 hex digits, without
    # a 0x prefix (which Vivado counts as two extra value characters).
    set_property OUTPUT_VALUE [format "%010X" $command_value] $command_probe
    commit_hw_vio $vio

    set deadline [expr {[clock milliseconds] + 5000}]
    while {[clock milliseconds] < $deadline} {
        set status [qcs_u24_jtag::read_status $vio $status_probe]
        set sequence [expr {($status >> 16) & 0xffff}]
        if {$sequence != $old_sequence} {
            set busy [expr {$status & 1}]
            set valid [expr {($status >> 1) & 1}]
            set success [expr {($status >> 2) & 1}]
            set error_code [expr {($status >> 4) & 0xf}]
            if {!$valid || $busy || !$success} {
                error [format "U24 I2C write failed: status=0x%08X error=%d" $status $error_code]
            }
            return $status
        }
        after 25
    }
    error "Timed out waiting for U24 I2C completion; inspect status before retrying"
}

proc qcs_u24_jtag::load_profile {profile_path} {
    if {![file isfile $profile_path]} { error "Profile file not found: $profile_path" }
    set device [lindex [get_hw_devices -filter {PART =~ *xcvu9p*}] 0]
    if {$device eq ""} { error "No xcvu9p hardware device found" }
    set vio [get_hw_vios -quiet -of_objects $device -filter {INSTANCE_NAME == management_probe}]
    if {[llength $vio] != 1} {
        error "management_probe VIO not found; program QCS_server_v1 and load its matching LTX first"
    }
    set vio [lindex $vio 0]
    set command_probe [qcs_u24_jtag::find_probe $vio probe_out0]
    set status_probe [qcs_u24_jtag::find_probe $vio probe_in0]

    set f [open $profile_path r]
    set writes 0
    set failed 0
    try {
        while {[gets $f line] >= 0} {
            set line [string trim $line]
            if {[regexp -nocase {^#\s*Delay\s+([0-9]+)\s*msec} $line -> delay_ms]} {
                after $delay_ms
                continue
            }
            if {$line eq "" || [string index $line 0] eq "#"} { continue }
            if {[string equal -nocase $line "Address,Data"]} { continue }
            set fields [split $line ,]
            if {[llength $fields] != 2} { error "Invalid profile row: $line" }
            set address [expr {[string trim [lindex $fields 0]]}]
            set data [expr {[string trim [lindex $fields 1]]}]
            if {$address < 0 || $address > 0x0bff || $data < 0 || $data > 0xff} {
                error "Out-of-range profile row: $line"
            }
            set page [expr {($address >> 8) & 0x1f}]
            set pointer [expr {$address & 0xff}]
            # VIO command: bit 30 page mode, page [29:25], mux [23:16],
            # write bit 15, I2C address 0x75 in [14:8], pointer [7:0],
            # data [39:32]. write_register inserts/toggles request bit 31.
            set command [expr {(wide($data) << 32) | (1 << 30) | (wide($page) << 25) | \
                              (0x02 << 16) | (1 << 15) | (0x75 << 8) | $pointer}]
            qcs_u24_jtag::write_register $vio $command_probe $status_probe $command
            incr writes
            if {$writes % 25 == 0} { puts "U24 profile: $writes writes completed" }
        }
    } on error {message options} {
        set failed 1
        return -options $options "U24 profile stopped after $writes writes: $message"
    } finally {
        close $f
    }
    puts "U24 profile load complete: $writes register writes"
    return $writes
}
