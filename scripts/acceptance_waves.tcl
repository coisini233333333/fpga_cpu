# 一次完整课程求和程序的验收波形。
#
# 测试平台 tb_course_isa 的首段程序为 1 到 100 的累加。它覆盖取指、
# 微地址跳转、访存、ADD、SUB、STORE、条件分支和 HALT。该脚本只记录
# 可解释的状态，避免把 256 字 RAM 全部写进 WDB。
set tb /tb_course_isa
set signals {}
foreach path {
    clk rst start running done fault cycles retired
    ia iq da dq dw wd acc mr pc
    dut/car dut/mar_r dut/mbr_r dut/ir_r dut/br_r dut/acc_r dut/mr_r dut/pc_r
    dut/uop dut/next_kind dut/next_target dut/fixed_next
    ram[160] ram[161] ram[162] ram[163] ram[164]
} {
    set obj [get_objects -quiet $tb/$path]
    if {![llength $obj]} {error "Missing acceptance waveform signal $tb/$path"}
    lappend signals $obj
}

restart
add_wave -radix hex {*}$signals
log_wave -r $tb/dut/*
# signals 是由 get_objects 返回的对象列表，变量展开不会把 RAM 下标中的
# 方括号当作 Tcl 命令替换，因而可以可靠记录数据区 A0 到 A4。
log_wave {*}$signals
save_wave_config acceptance_sum.wcfg

# ACCEPTANCE_ONLY 让测试平台在课程求和通过后结束，因此波形中只包含
# 这一段程序的完整执行，而不会混入后续独立指令子测试。
run all
puts "ACCEPTANCE_WAVE_CAPTURED"
quit
