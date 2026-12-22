# HX7A75C 开发板的顶层引脚约束，目标器件为 XC7A75T-FGG484-2。
# 管脚来自开发板手册图 3-7 与图 3-25。顶层端口定义见 rtl/soc/fpga_cpu_top.sv。
# 配置银行使用 3.3 V，需与板卡的 VCCO 供电一致。
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
# 系统时钟输入
set_property -dict {PACKAGE_PIN Y18 IOSTANDARD LVCMOS33} [get_ports sys_clk]
# 板载 50 MHz 时钟，20 ns 周期是时序分析和 UART 分频的基准。
create_clock -period 20.000 -name sys_clk [get_ports sys_clk]
# KEY1 是低有效复位，KEY2 是低有效运行触发。两者所在 IO 银行为 1.5 V。
# 低有效板级复位
set_property -dict {PACKAGE_PIN E3 IOSTANDARD LVCMOS15} [get_ports sys_rst_n]
# 低有效启动按键
set_property -dict {PACKAGE_PIN G4 IOSTANDARD LVCMOS15} [get_ports key_n]
# FTDI USB-UART 接收和发送端使用 3.3 V CMOS 电平。
# 串口接收
set_property -dict {PACKAGE_PIN W20 IOSTANDARD LVCMOS33} [get_ports uart_rxd]
# 串口发送
set_property -dict {PACKAGE_PIN W19 IOSTANDARD LVCMOS33} [get_ports uart_txd]
# 状态灯0
set_property -dict {PACKAGE_PIN AA6 IOSTANDARD LVCMOS33} [get_ports {led[0]}]
# 状态灯1
set_property -dict {PACKAGE_PIN V7 IOSTANDARD LVCMOS33} [get_ports {led[1]}]

# 复位、按键和串口输入相对 sys_clk 异步。仅切断输入端到逻辑的原始路径，
# 同步器之后的内部路径仍参与时序分析。
set_false_path -from [get_ports {sys_rst_n key_n uart_rxd}]
# UART 和 LED 为外部观察端，没有接收时钟，输出路径不参与同步时序收敛。
set_false_path -to [get_ports {uart_txd led[*]}]

# 共阳数码管，段选低有效，位选高有效。SW6 拨上。
set_property -dict {PACKAGE_PIN AB18 IOSTANDARD LVCMOS33} [get_ports {seg_n[0]}]
set_property -dict {PACKAGE_PIN U17 IOSTANDARD LVCMOS33} [get_ports {seg_n[1]}]
set_property -dict {PACKAGE_PIN U18 IOSTANDARD LVCMOS33} [get_ports {seg_n[2]}]
set_property -dict {PACKAGE_PIN P14 IOSTANDARD LVCMOS33} [get_ports {seg_n[3]}]
set_property -dict {PACKAGE_PIN R14 IOSTANDARD LVCMOS33} [get_ports {seg_n[4]}]
set_property -dict {PACKAGE_PIN R18 IOSTANDARD LVCMOS33} [get_ports {seg_n[5]}]
set_property -dict {PACKAGE_PIN T18 IOSTANDARD LVCMOS33} [get_ports {seg_n[6]}]
set_property -dict {PACKAGE_PIN N17 IOSTANDARD LVCMOS33} [get_ports {seg_n[7]}]
set_property -dict {PACKAGE_PIN Y19 IOSTANDARD LVCMOS33} [get_ports {seg_sel[0]}]
set_property -dict {PACKAGE_PIN V18 IOSTANDARD LVCMOS33} [get_ports {seg_sel[1]}]
set_property -dict {PACKAGE_PIN V19 IOSTANDARD LVCMOS33} [get_ports {seg_sel[2]}]
set_property -dict {PACKAGE_PIN AA19 IOSTANDARD LVCMOS33} [get_ports {seg_sel[3]}]
set_property -dict {PACKAGE_PIN AB20 IOSTANDARD LVCMOS33} [get_ports {seg_sel[4]}]
set_property -dict {PACKAGE_PIN V17 IOSTANDARD LVCMOS33} [get_ports {seg_sel[5]}]
set_property -dict {PACKAGE_PIN W17 IOSTANDARD LVCMOS33} [get_ports {seg_sel[6]}]
set_property -dict {PACKAGE_PIN AA18 IOSTANDARD LVCMOS33} [get_ports {seg_sel[7]}]
