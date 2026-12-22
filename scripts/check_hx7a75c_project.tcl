# Reopen the saved project from disk and elaborate the top, just like
# Open Elaborated Design in the GUI. No synthesis run is reset or launched.
set root [file normalize [file join [file dirname [info script]] ..]]
set xpr [file join $root vivado hx7a75c fpga_cpu_course_hx7a75c.xpr]
open_project $xpr
foreach fs {sources_1 constrs_1 sim_1 sim_course_isa sim_serial_course} {
    set files [get_files -of_objects [get_filesets $fs]]
    if {![llength $files]} {error "Empty fileset $fs"}
    foreach f $files {
        if {![file isfile $f]} {error "Missing source: $f"}
    }
}
if {[get_property TOP [get_filesets sources_1]] ne "fpga_cpu_top"} {error "Wrong top"}
if {[get_property TOP [get_filesets sim_1]] ne "tb_course"} {error "Wrong testbench"}
set_param general.maxThreads 4
synth_design -rtl -name inspect -top fpga_cpu_top
foreach ref {cpu_course image_loader uart_phy} {
    set cells [get_cells -hierarchical -filter "REF_NAME =~ ${ref}*"]
    if {![llength $cells]} {error "Missing module $ref"}
    puts "RTL_MODULE $ref : $cells"
}
puts "PROJECT_CHECK_PASS"
close_design
close_project
