# HX7A75C 的无工程批处理构建入口。默认构建高级 CPU，传入 ila 时插入调试核。
# 在预期的构建目录执行，产物会写入当前目录，避免污染源码树。
set root [file normalize [file join [file dirname [info script]] ..]]
if {$argc > 1 || ($argc == 1 && [lindex $argv 0] ne "ila")} {
    error "Expected no arguments or ila"
}
# 固定并行度，让不同主机上的资源占用保持可预期。
set_param general.maxThreads 4
# 只读取高级 CPU 和 SoC 源码。课程核由 build_7020.tcl 选择性构建。
foreach source [lsort [glob -directory [file join $root rtl] {{advanced,soc}/*.sv}]] {
    read_verilog -sv $source
}
# XDC 提供实板时钟、按键、UART 与 LED 约束。
read_xdc [file join $root boards hx7a75c.xdc]
synth_design -top fpga_cpu_top -part xc7a75tfgg484-2 -generic ADVANCED=1
# ILA 必须在综合网表存在后插入，随后与设计一同实现。
if {$argc == 1} {
    write_checkpoint -force synthesized.dcp
    source [file join $root scripts hx7a75c_ila.tcl]
}
opt_design
place_design
phys_opt_design
route_design
# 这些报告是验收构建结果的依据，下面的时序门禁阻止负裕量位流生成。
report_utilization -file utilization.rpt
report_timing_summary -report_unconstrained -file timing.rpt
report_drc -file drc.rpt
foreach type {max min} {
    set path [get_timing_paths -delay_type $type -max_paths 1]
    if {[llength $path] != 1 || [get_property SLACK $path] < 0} {
        error "Timing gate failed for $type delay"
    }
}
# .ltx 保存 ILA 探针名称到网表节点的映射，必须配套同一份 .bit 使用。
if {$argc == 1} {
    write_debug_probes -force fpga_cpu_advanced_hx7a75c_ila.ltx
    write_bitstream -force fpga_cpu_advanced_hx7a75c_ila.bit
} else {
    write_bitstream -force fpga_cpu_advanced_hx7a75c.bit
}
