# 由 capture_hx7a75c.ps1 在一次性暂存目录中调用。
# 该脚本配置带 ILA 的位流，并在每次触发前要求 PowerShell 注入对应 UART 刺激。
set bit [file normalize fpga_cpu_advanced_hx7a75c_ila.bit]
set ltx [file normalize fpga_cpu_advanced_hx7a75c_ila.ltx]
if {![file isfile $bit] || ![file isfile $ltx]} {error "Missing matching debug bitstream and probes"}

# 位流和 .ltx 必须来自同一构建，否则探针名称和连接关系可能失效。
open_hw_manager
connect_hw_server -url localhost:3121
set targets [get_hw_targets]
if {[llength $targets] != 1} {error "Expected one JTAG target"}
open_hw_target [lindex $targets 0]
set dev [get_hw_devices -filter {PART == xc7a75t}]
if {[llength $dev] != 1} {error "Expected one XC7A75T"}
set_property PROGRAM.FILE $bit $dev
set_property PROBES.FILE $ltx $dev
program_hw_devices $dev
refresh_hw_device $dev
set ila [get_hw_ilas -of_objects $dev]
if {[llength $ila] != 1} {error "Expected one ILA"}
puts "ILA_PROBES=[get_hw_probes -of_objects $ila]"

# arm ILA，向外部协调器发出 stimulus 请求，等待其完成，再导出 CSV 结果。
proc capture {ila name pattern edge stimulus} {
    reset_hw_ila -reset_compare_values true $ila
    set_property CONTROL.DATA_DEPTH 8192 $ila
    set_property CONTROL.TRIGGER_POSITION 512 $ila
    set probe [get_hw_probes -quiet -of_objects $ila -filter "NAME =~ \"$pattern\""]
    if {[llength $probe] != 1} {error "Expected one trigger probe matching $pattern: $probe"}
    set_property TRIGGER_COMPARE_VALUE "eq1'b$edge" $probe
    run_hw_ila $ila
    # Python 在 Vivado 的 Windows 运行环境之外启动，避免 DLL 与编码环境互相干扰。
    set request [open "${name}.tmp" w]
    puts $request $stimulus
    close $request
    file rename "${name}.tmp" "${name}.request"
    set deadline [expr {[clock milliseconds] + 15000}]
    while {![file exists "${name}.done"]} {
        if {[clock milliseconds] >= $deadline} {error "Timed out waiting for $name stimulus"}
        after 50
    }
    set reply [open "${name}.done" r]
    set rc [string trim [read $reply]]
    close $reply
    if {$rc ne "0"} {error "Stimulus for $name failed ($rc)"}
    wait_on_hw_ila -timeout 0.20 $ila
    set data [upload_hw_ila_data $ila]
    write_hw_ila_data -force -csv_file "${name}.csv" $data
}

capture $ila uart_rx "*uart_rxd*" F uart
capture $ila uart_tx "*uart_txd*" F uart
capture $ila stop "*cpu_stop" R stop
capture $ila reorder "*cpu_start" R reorder
close_hw_target
disconnect_hw_server
