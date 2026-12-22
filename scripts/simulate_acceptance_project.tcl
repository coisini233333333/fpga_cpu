# 在标准 Vivado 工程中运行课程求和的完整验收波形。
set root [file normalize [file join [file dirname [info script]] ..]]
open_project [file join $root vivado hx7a75c fpga_cpu_course_hx7a75c.xpr]
launch_simulation -simset sim_course_isa -mode behavioral
source [file join $root scripts acceptance_waves.tcl]
close_sim -force
close_project
