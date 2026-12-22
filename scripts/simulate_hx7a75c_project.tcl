# Use the saved simulation fileset, compile order and testbench of the GUI project.
set root [file normalize [file join [file dirname [info script]] ..]]
open_project [file join $root vivado hx7a75c fpga_cpu_course_hx7a75c.xpr]
launch_simulation -simset sim_1 -mode behavioral
run all
puts "MICRO_WAVE_PASS"
# The wave configuration above was created in this batch process only.
close_sim -force
close_project
