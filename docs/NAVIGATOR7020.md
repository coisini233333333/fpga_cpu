# 领航者 Zynq 7020 适配指南

[项目首页](../README.md) · [构建脚本](../scripts/README.md) · [7020 验证记录](PREBOARD.md)

本页适用于备用硬件目标。HX7A75C 使用独立的 [引脚约束](../boards/hx7a75c.xdc) 和 [构建入口](../scripts/build_hx7a75c.tcl)。

适用板卡为领航者底板与 7020 核心板组合。Vivado 器件选用 `xc7z020clg400-2`，依据配套的 7020 UART 示例工程。配置前请核对核心板丝印、底板版本与串口编号。

| 功能 | PL 引脚 | 参数 |
|---|---|---|
| 系统时钟 | U18 | 50 MHz |
| 系统复位 | N16 | 低有效 |
| 启动按键 | L14 | 低有效、20 ms 消抖 |
| PL UART RX | T19 | 115200、8N1 |
| PL UART TX | J15 | 115200、8N1 |
| 状态 LED | H15、L15 | LVCMOS33 |

引脚交叉核对来源为开发板资料中的 `NAVIGATOR_ZYNQ_IO.xdc` 和配套的 `11_key_led`、`19_uart_loopback`。位流使用 PL 自带时钟、BRAM 和 UART，不要求 PS 初始化 DDR 或启动系统。

## 构建与检查

在仓库根目录运行 PowerShell。

```powershell
.\scripts\run_sim.ps1 -Suite course
.\scripts\run_sim.ps1 -Suite advanced
.\scripts\run_sim.ps1 -Suite serial_course
.\scripts\run_sim.ps1 -Suite serial_advanced
.\scripts\run_sim.ps1 -Suite differential_course
.\scripts\run_sim.ps1 -Suite differential_advanced
.\scripts\build_7020.ps1 -Profile course
.\scripts\build_7020.ps1 -Profile advanced
python scripts/package_7020.py
```

两种配置的输出位流分别位于 `build/navigator7020/course/` 和 `build/navigator7020/advanced/`。构建脚本在写位流前检查实现后的最差 setup/hold 路径，保留 timing、DRC、CDC 和 utilization 报告。实际资源与时序写入验收记录。

也可运行 `.\scripts\verify_preboard.ps1 -Rebuild`。该入口依次执行上位机单测、六个 XSim 套件、两次位流构建和打包。各套件的成功路径记录在 `build/sim_<suite>/latest_success.txt`。发布包包含两套位流、运行报告、源码及预编译的 5050 求和程序。

## 操作顺序

1. 在 Vivado Hardware Manager 连接 JTAG，确认器件为 XC7Z020 后选择对应配置的位流。
2. 在系统中辨认板载 PL USB-UART 所对应的 COM 口，连接上位机。
3. 编译或汇编与位流配置一致的镜像，下载完成后等待 ARMED。
4. 按一次 L14 对应的按键。完成后从串口读取 ACK 中的状态、ACC/MR 和运行计数。

用打包中的高级配置快速验证时，将下列示例的 COM5 改为系统识别的 PL 串口。

```powershell
python -m pip install -r host/requirements.txt
python host/fpga_host.py --port COM5 load demo_images/advanced/sum.manifest.json
# 按板上启动键
python host/fpga_host.py --port COM5 result
```

预期 `state=5`、`acc=5050`、`mr=0`。每次独立命令会保留该串口的序号和会话，调试时对同一个 COM 口一次只运行一个上位机进程。

LED 从高到低为 `led[1:0]`。00 表示空闲或下载，01 表示已就绪或执行中，10 表示正常结束，11 表示故障或下载校验失败。实际数值通过串口读取。

实际协议由实现和端到端仿真共同冻结。下载采用连续地址镜像，BEGIN_LOAD 使用入口字地址、镜像字数和原始镜像 CRC32。回读校验成功后才能启动。应用内存入口、地址范围、状态管理由配置和加载器共同限制。
