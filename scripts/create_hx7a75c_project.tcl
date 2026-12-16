# Create a browsable Vivado project for the HX7A75C advanced CPU.
#
# Usage from the repository root:
#   vivado -mode batch -source scripts/create_hx7a75c_project.tcl
#   vivado -mode batch -source scripts/create_hx7a75c_project.tcl -tclargs C:/path/to/project
#   vivado -mode batch -source scripts/create_hx7a75c_project.tcl -tclargs C:/path/to/project -force
#
# The project owns only Vivado metadata.  RTL, constraints and test benches are
# referenced from their source directories, which keeps the command-line build
# and the GUI project on exactly the same implementation.

set repo_root [file normalize [file join [file dirname [info script]] ..]]
set project_dir [file join $repo_root vivado hx7a75c]
set replace_existing 0

if {$argc > 2} {
    error "Expected: ?project-directory? ?-force?"
}
if {$argc >= 1} {
    if {[lindex $argv 0] eq "-force"} {
        set replace_existing 1
    } else {
        set project_dir [file normalize [lindex $argv 0]]
    }
}
if {$argc == 2} {
    if {[lindex $argv 1] ne "-force"} {
        error "The second argument must be -force"
    }
    set replace_existing 1
}

# Replacing an existing .xpr is deliberately opt-in.  This protects waveform
# setups and GUI preferences a maintainer may have saved in the project.
set project_name fpga_cpu_advanced_hx7a75c
set project_file [file join $project_dir "$project_name.xpr"]
if {[file exists $project_file] && !$replace_existing} {
    error "Project already exists: $project_file. Re-run with -force to recreate it."
}

file mkdir $project_dir
if {$replace_existing} {
    create_project -force $project_name $project_dir -part xc7a75tfgg484-2
} else {
    create_project $project_name $project_dir -part xc7a75tfgg484-2
}
set_property target_language Verilog [current_project]
set_property simulator_language Mixed [current_project]
set_property default_lib xil_defaultlib [current_project]
set_property source_mgmt_mode All [current_project]

# Vivado persists sources relative to the project directory. An
# .xpr copied together with this repository therefore continues to point to
# the editable source tree rather than to an old machine-specific path.
cd $project_dir
set rel_root $repo_root

# Keep every design file in its original source directory.  Adding the course
# core as a library source makes its implementation available for inspection;
# the selected synthesis top still instantiates only the advanced core.
set synth_sources [concat \
    [lsort [glob -nocomplain -directory [file join $rel_root rtl advanced] *.sv]] \
    [lsort [glob -nocomplain -directory [file join $rel_root rtl course] *.v]] \
    [lsort [glob -nocomplain -directory [file join $rel_root rtl soc] *.sv]]]
if {[llength $synth_sources] == 0} {
    error "No synthesizable RTL was found below $repo_root/rtl"
}
add_files -norecurse -fileset sources_1 $synth_sources
foreach source $synth_sources {
    if {[file extension $source] eq ".sv"} {
        set_property file_type SystemVerilog [get_files -of_objects [get_filesets sources_1] $source]
    }
}

set constraint [file join $rel_root boards hx7a75c.xdc]
if {![file exists $constraint]} {
    error "Constraint file missing: $constraint"
}
add_files -norecurse -fileset constrs_1 $constraint

set_property top fpga_cpu_top [get_filesets sources_1]
set_property generic "ADVANCED=1" [get_filesets sources_1]

# Each test bench gets its own simulation fileset.  In the GUI choose the set
# in Flow Settings, then click Run Simulation.  Every set inherits sources_1,
# so waveform hierarchy reaches both fpga_cpu_top and its CPU submodules.
proc create_simset {name top files} {
    if {[llength [get_filesets -quiet $name]] == 0} {create_fileset -simset $name}
    set_property SOURCE_SET sources_1 [get_filesets $name]
    set_property top $top [get_filesets $name]
    set_property xsim.simulate.runtime all [get_filesets $name]
    if {[llength $files] != 0} {
        add_files -norecurse -fileset $name $files
        foreach source $files {
            if {[file extension $source] eq ".sv"} {
                set_property file_type SystemVerilog [get_files -of_objects [get_filesets $name] $source]
            }
        }
    }
}

set sim_dir [file join $rel_root sim]
create_simset sim_1 tb_advanced [list [file join $sim_dir tb_advanced.sv]]
create_simset sim_course tb_course [list [file join $sim_dir tb_course.sv]]
create_simset sim_serial_advanced tb_serial [list [file join $sim_dir tb_serial.sv]]
if {[file exists [file join $sim_dir tb_course_isa.sv]]} {
    create_simset sim_course_isa tb_course_isa [list [file join $sim_dir tb_course_isa.sv]]
}

current_fileset -simset [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
close_project

puts "VIVADO_PROJECT=$project_file"
puts "ACTIVE_SIMSET=sim_1"
puts "SYNTHESIS_TOP=fpga_cpu_top (ADVANCED=1)"

