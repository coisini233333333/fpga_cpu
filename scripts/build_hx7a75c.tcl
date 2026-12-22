# HX7A75C 的无工程批处理构建入口。生成带 UART 步进功能的课程核位流。
# 在预期的构建目录执行，产物会写入当前目录，避免污染源码树。
set root [file normalize [file join [file dirname [info script]] ..]]
if {$argc != 0} { error "The course bitstream build takes no arguments" }
# 固定并行度，让不同主机上的资源占用保持可预期。
set_param general.maxThreads 4
read_verilog [file join $root rtl course cpu_course.v]
foreach source [lsort [glob -directory [file join $root rtl soc] *.sv]] {
    read_verilog -sv $source
}
# XDC 提供实板时钟、按键、UART 与 LED 约束。
read_xdc [file join $root boards hx7a75c.xdc]
synth_design -top fpga_cpu_top -part xc7a75tfgg484-2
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
write_bitstream -force fpga_cpu_course_hx7a75c.bit
