# 综合后插入到 HX7A75C 设计的 ILA。采样时钟为 50 MHz CPU 时钟。
# 信号名称包含综合网表可能出现的别名，get_probe_net 会在候选名中寻找唯一匹配。
proc get_probe_net {names} {
    foreach name $names {
        set net [get_nets -quiet -hierarchical -filter "NAME == \"$name\""]
        if {[llength $net] == 1} {return $net}
    }
    # Vivado can append a different numeric suffix each time an array is flattened.
    # Compare the full original bus name and bit index before accepting a match.
    set matches {}
    foreach net [get_nets -quiet -hierarchical -filter {MARK_DEBUG == 1}] {
        set base [regsub {_[0-9]+$} [get_property NAME $net] {}]
        if {[lsearch -exact $names $base] >= 0} {lappend matches $net}
    }
    if {[llength $matches] == 1} {return [lindex $matches 0]}
    puts "Available debug nets: [get_nets -hierarchical -filter {MARK_DEBUG == 1}]"
    error "ILA signal not found: $names"
}
# 8192 个采样点可覆盖 UART 字节和启动后的短程序执行过程。
create_debug_core bench_ila ila
set_property C_DATA_DEPTH 8192 [get_debug_cores bench_ila]
set_property port_width 1 [get_debug_ports bench_ila/clk]
# 探针时钟接至全局时钟缓冲器输出，避免使用局部逻辑时钟。
set clkbuf [get_cells -hierarchical -filter {REF_NAME == BUFG}]
connect_debug_port bench_ila/clk [get_nets -of_objects [get_pins -of_objects $clkbuf -filter {REF_PIN_NAME == O}]]
# 按外部通信、控制状态、流水线状态和可见指示灯排列探针。
set probes [list \
    {cpu_stop loader/cpu_stop} {running advanced.core/running} {done advanced.core/done} \
    {uart_rxd_IBUF serial/rx} {uart_txd_OBUF serial/tx} {rx_valid serial/rx_valid} \
    {cpu_start loader/cpu_start} {fault advanced.core/fault} \
    {advanced.core/fetch_pending advanced.core/frontend/fetch_pending} {advanced.core/decode_pending advanced.core/frontend/decode_pending} {advanced.core/mul_busy advanced.core/mul_busy_reg_n_0} \
    {{advanced.core/rob_exec_started[2]_2} {advanced.core/rob_exec_started[2]}} \
    {{advanced.core/rob_exec_started[3]_3} {advanced.core/rob_exec_started[3]}} \
    {{led_OBUF[0]} {led[0]}} {{led_OBUF[1]} {led[1]}}]
set index 0
# ILA 的 clk 是第 0 端口，数据探针从 probe1 开始创建。
foreach candidates $probes {
    if {$index > 0} {create_debug_port bench_ila probe}
    set port bench_ila/probe$index
    set_property port_width 1 [get_debug_ports $port]
    set net [get_probe_net $candidates]
    puts "ILA $port <- $net"
    connect_debug_port $port $net
    incr index
}
# 保留原有单比特探针编号，再按低位在前的顺序接出微地址和 CBR 运算字段。
foreach signal {car cbr_kind} {
    set nets {}
    for {set i 0} {$i < 5} {incr i} {
        set bitname [format {%s[%d]} $signal $i]
        lappend nets [get_probe_net [list advanced.core/$bitname advanced.core/frontend/$bitname]]
    }
    create_debug_port bench_ila probe
    set port bench_ila/probe$index
    set_property port_width 5 [get_debug_ports $port]
    connect_debug_port $port $nets
    incr index
}
