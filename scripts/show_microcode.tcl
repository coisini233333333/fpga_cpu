# Source this in the Vivado Tcl console with sim_1 or sim_course_isa open.
# Save only the control/data signals needed for one demonstration.
set tb ""
foreach candidate {tb_advanced tb_course_isa} {
    if {[llength [get_objects -quiet /$candidate/dut/car]]} {
        set tb /$candidate
        break
    }
}
if {$tb eq ""} {error "Open a behavioral simulation of tb_advanced or tb_course_isa first"}
set signals {}
foreach path {
    clk start running ia iq dut/frontend/mbr dut/frontend/ir dut/car
    dut/frontend/cm_step dut/frontend/cm_next dut/frontend/cm_kind
    dut/cbr_valid dut/cbr_kind dut/cbr_src_sel dut/cbr_mem_need
    dut/cbr_write_acc dut/cbr_write_mr dut/ready dut/accept
    dut/rob_count dut/rob_head dut/rob_tail dut/eligible dut/issue dut/grant
    dut/mul_busy da dq dw wd acc mr pc retired fault done
} {
    set obj [get_objects -quiet $tb/$path]
    if {![llength $obj]} {error "Missing waveform signal $tb/$path"}
    lappend signals $obj
}
restart
add_wave -radix hex {*}$signals
run 500 ns
