# HX7A75C 的 JTAG 配置工具。无参数时只枚举并校验连接，带参数时配置指定 bitstream。
# 用法 vivado -mode batch -source scripts/program_hx7a75c.tcl -tclargs path/to/design.bit
if {$argc > 1} { error "Expected zero or one bitstream argument" }
# 明确要求唯一的 JTAG 目标与唯一的 XC7A75T，避免把位流写到邻近设备。
open_hw_manager
connect_hw_server -url localhost:3121
set targets [get_hw_targets]
if {[llength $targets] != 1} { error "Expected one JTAG target, found: $targets" }
open_hw_target [lindex $targets 0]
set devices [get_hw_devices -filter {PART == xc7a75t}]
if {[llength $devices] != 1} { error "Expected one xc7a75t, found: [get_hw_devices]" }
set dev [lindex $devices 0]
puts "JTAG_DEVICE=$dev PART=[get_property PART $dev]"
# PROGRAM.FILE 仅影响易失配置 RAM。断电后需要再次配置。
if {$argc == 1} {
    set bit [file normalize [lindex $argv 0]]
    if {![file isfile $bit]} { error "Bitstream missing: $bit" }
    set_property PROGRAM.FILE $bit $dev
    program_hw_devices $dev
    refresh_hw_device $dev
    puts "JTAG_PROGRAMMED=$dev"
}
close_hw_target
disconnect_hw_server
