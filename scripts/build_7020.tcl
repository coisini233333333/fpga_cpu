# Navigator 7020 参考板的批处理构建入口。
# 例子 vivado -mode batch -source scripts/build_7020.tcl -tclargs advanced
if {$argc != 1 || [lindex $argv 0] ni {course advanced}} {
    error "Specify exactly one profile: course or advanced"
}
# profile 选择课程核或高级核，输出互相隔离以保留可追溯的构建结果。
set profile [lindex $argv 0]
set root [file normalize [file join [file dirname [info script]] ..]]
set out [file join [pwd] $profile]
file mkdir $out
set part xc7z020clg400-2
# 固定线程数以避免教学机上的过度资源占用。
set_param general.maxThreads 4
foreach file [lsort [concat [glob [file join $root rtl soc *.sv]] \
                            [glob -nocomplain [file join $root rtl $profile *.sv] \
                                             [file join $root rtl $profile *.v]]]] {
    read_verilog -sv $file
}
# 读取参考板时钟和外设引脚约束。
read_xdc [file join $root boards navigator7020.xdc]
synth_design -top fpga_cpu_top -part $part -generic ADVANCED=[expr {$profile eq "advanced"}]
# 保留综合网表和实现后资源报告，便于定位资源变化发生的阶段。
report_utilization -file [file join $out utilization_synth.rpt]
opt_design
place_design
phys_opt_design
route_design
write_checkpoint -force [file join $out routed.dcp]
report_utilization -file [file join $out utilization.rpt]
report_timing_summary -report_unconstrained -file [file join $out timing.rpt]
report_drc -file [file join $out drc.rpt]
report_cdc -file [file join $out cdc.rpt]
# 最大和最小时序均须非负，才允许写出可部署位流。
foreach type {max min} {
    set path [get_timing_paths -delay_type $type -max_paths 1]
    if {[llength $path] != 1 || [get_property SLACK $path] < 0.0} {
        error "Timing gate failed for delay_type=$type; bitstream not written"
    }
}
write_bitstream -force [file join $out fpga_cpu_${profile}_navigator7020.bit]
