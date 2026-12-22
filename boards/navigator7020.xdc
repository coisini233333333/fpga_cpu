# Navigator 参考板顶层引脚约束，目标器件为 XC7Z020-CLG400-2。
# 本文件仅服务于参考构建。HX7A75C 实板构建使用 hx7a75c.xdc。
# 系统时钟输入
set_property -dict {PACKAGE_PIN U18 IOSTANDARD LVCMOS33} [get_ports sys_clk]
# 50 MHz 主时钟，同时作为 CPU、UART 和片上存储器的时序基准。
create_clock -name sys_clk -period 20.000 [get_ports sys_clk]
# 低有效板级复位
set_property -dict {PACKAGE_PIN N16 IOSTANDARD LVCMOS33} [get_ports sys_rst_n]
# 低有效启动按键
set_property -dict {PACKAGE_PIN L14 IOSTANDARD LVCMOS33} [get_ports key_n]
# 串口接收
set_property -dict {PACKAGE_PIN T19 IOSTANDARD LVCMOS33} [get_ports uart_rxd]
# 串口发送
set_property -dict {PACKAGE_PIN J15 IOSTANDARD LVCMOS33} [get_ports uart_txd]
# 状态灯0
set_property -dict {PACKAGE_PIN H15 IOSTANDARD LVCMOS33} [get_ports {led[0]}]
# 状态灯1
set_property -dict {PACKAGE_PIN L15 IOSTANDARD LVCMOS33} [get_ports {led[1]}]
# 所有外部输入相对 sys_clk 异步。仅切断物理端口到同步器的路径，
# 同步器之后的路径仍由 Vivado 完整检查。
set_false_path -from [get_ports {sys_rst_n key_n uart_rxd}]
# UART 和状态 LED 面向外部设备，没有同步接收时钟。
set_false_path -to [get_ports {uart_txd led[*]}]
