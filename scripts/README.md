# 构建、仿真与板级调试

[返回项目首页](../README.md) · [SoC 与接口](../rtl/soc/README.md) · [高级 CPU](../rtl/advanced/README.md) · [课程 CPU](../rtl/course/README.md) · [实板回归记录](../docs/HX7A75C_REGRESSION.md)

本目录把可综合 RTL 变成 FPGA 位流，也提供从单元测试到串口集成仿真的统一入口。项目有两条硬件目标。

| 目标 | 器件 | 约束文件 | 状态 | 使用场景 |
| --- | --- | --- | --- | --- |
| HX7A75C | XC7A75T-FGG484-2 | [hx7a75c.xdc](../boards/hx7a75c.xdc) | 当前实板目标 | 生成高级 CPU 位流、JTAG 配置、ILA 采样 |
| Navigator 7020 | XC7Z020-CLG400-2 | [navigator7020.xdc](../boards/navigator7020.xdc) | 参考构建目标 | 同时构建课程核和高级核、生成可交付参考包 |

所有构建使用 50 MHz `sys_clk`。FPGA 上的程序并不写入位流，位流只部署 CPU、64K×16 主存、UART 装载器和外设。应用程序由上位机在位流运行后经 UART 写入主存，详细数据路径见 [SoC 文档](../rtl/soc/README.md)。

## 标准 Vivado 工程

双击 [Open_HX7A75C.cmd](../vivado/Open_HX7A75C.cmd)。若路径含中文或空格，脚本会给当前仓库临时分配空闲盘符，关闭 Vivado 后释放。请保留启动窗口。默认安装目录为 `G:\AMDDesignTools\2025.2\Vivado\bin`，也可以给 [启动脚本](open_hx7a75c.ps1) 传入 `-VivadoBin`。

工程文件位于 [vivado/hx7a75c](../vivado/hx7a75c/fpga_cpu_advanced_hx7a75c.xpr)。在 Sources → Hierarchy 查看实例，或从 RTL Analysis → Open Elaborated Design → Schematic 查看连线。选中仿真集后使用 Make Active，再运行 Run Behavioral Simulation。

| 文件集 | 顶层 / 内容 | 建议观察 |
| --- | --- | --- |
| sources_1 | fpga_cpu_top，ADVANCED=1 | advanced.core、frontend、control_store、micro_dispatch、alu、scheduler、serial、loader |
| constrs_1 | hx7a75c.xdc | 50 MHz 时钟、按键、UART、LED |
| sim_1 | tb_advanced | 默认。微指令控制、CBR 停顿、乱序、停止 |
| sim_course_isa | tb_course_isa | 高级核执行讲义原始程序，检查 A4 及 MR |
| sim_course | tb_course | 独立的 8 位地址课程核 |
| sim_serial_advanced | tb_serial | UART 帧和校验。完整 C++ 镜像用下方 serial_advanced 脚本生成并传入 |

```powershell
# 打开图形界面、仅验证 RTL 层级、从工程运行默认仿真，三选一
./scripts/open_hx7a75c.ps1
./scripts/open_hx7a75c.ps1 -Check
./scripts/open_hx7a75c.ps1 -Simulate
```

### 查看微指令波形

在 `sim_1` 或 `sim_course_isa` 的行为仿真窗口，执行下面的 Tcl 命令。它会从头运行 500 ns，加入 CAR、CM、CBR、取指、ROB 发射、主存写入和提交信号。继续点击 Run All 可以看到全部测试。脚本只选择需要的信号，避免把整块 RAM 记录进波形。

```tcl
source [file normalize [file join [get_property DIRECTORY [current_project]] .. .. scripts show_microcode.tcl]]
```

[工程生成器](create_hx7a75c_project.tcl) 通过相对引用使用仓库源文件。需要从零创建时运行 `./scripts/create_hx7a75c_project.ps1`。已存在的工程要重建时先关闭 Vivado、保存自定义设置，再添加 `-Force`。GUI 默认生成常规位流，采集内部微地址时使用下方带 ILA 的批处理构建。

## 快速开始

以下命令以项目根目录为当前目录。请先按 [工具链说明](../docs/TOOLCHAIN.md) 安装 Vivado，并将 `-VivadoBin` 改为本机 Vivado `bin` 目录。

先运行快速的主机与编译器测试。

```powershell
python -m unittest discover -s tests -p 'host_test_*.py'
```

运行高级核的端到端 UART 仿真。它会将 [sum_1_100.cpp](../examples/sum_1_100.cpp) 编译为机器码，在仿真中经 UART 写入主存，再运行并检查返回结果。

```powershell
.\scripts\run_sim.ps1 -Suite serial_advanced
```

运行完整上板前门禁。该命令包含课程核和高级核仿真、软件差分测试和串口集成测试。加入 `-Rebuild` 时还会为 Navigator 7020 完整实现两种位流，耗时明显增加。

```powershell
.\scripts\verify_preboard.ps1
.\scripts\verify_preboard.ps1 -Rebuild
```

每次仿真写入独立的 `build/sim_<suite>/<时间戳>_<随机串>` 目录。`latest_success.txt` 指向最近一次通过的目录，日志 `xsim.log` 中必须同时存在 `PASS` 且没有 `Fatal:` 或 `ERROR:`。

## 脚本索引

| 文件 | 做什么 | 直接使用时要知道什么 |
| --- | --- | --- |
| [run_sim.ps1](run_sim.ps1) | 运行一组 Vivado 仿真 | `-Suite` 可选 `course`、`advanced`、`isa_advanced`、`differential_course`、`differential_advanced`、`serial_course`、`serial_advanced` |
| [verify_preboard.ps1](verify_preboard.ps1) | 执行发布前测试门禁 | 这是修改 RTL、协议或编译器后的首选检查入口 |
| [build_hx7a75c.tcl](build_hx7a75c.tcl) | 构建 HX7A75C 高级核 | 无参数生成普通版，参数 `ila` 生成匹配的 `.bit` 和 `.ltx` |
| [program_hx7a75c.tcl](program_hx7a75c.tcl) | 通过 JTAG 查询或配置 HX7A75C | 带位流路径时配置易失 SRAM，断电后须重新配置 |
| [capture_hx7a75c.ps1](capture_hx7a75c.ps1) | 协调 JTAG ILA 和 UART 刺激 | 要求已连接 JTAG、指定串口和带 ILA 的构建产物 |
| [hx7a75c_ila.tcl](hx7a75c_ila.tcl) | 在综合网表中插入 ILA | 由 `build_hx7a75c.tcl ila` 调用，不单独执行 |
| [build_7020.ps1](build_7020.ps1) | 为 Navigator 7020 构建一个 CPU 配置 | 拷贝到临时 ASCII 路径后调用 Tcl，并为源文件写入哈希清单 |
| [build_7020.tcl](build_7020.tcl) | Navigator 的综合、实现和时序门禁 | 接收唯一参数 `course` 或 `advanced` |
| [package_7020.py](package_7020.py) | 打包 Navigator 交付物 | 先比较源文件 SHA-256，拒绝任何陈旧位流 |
| [sim_waves.tcl](sim_waves.tcl) | 控制批处理 XSim 结束方式 | 默认保存断言日志，调试时可手工加入少量波形 |

## HX7A75C 构建与配置

从适合保存大文件的构建目录执行 Vivado 批处理。构建目录中将生成报告、检查点和位流，源码目录不会产生大型实现缓存。

```powershell
New-Item -ItemType Directory -Force build\hx7a75c_manual | Out-Null
Push-Location build\hx7a75c_manual
vivado -mode batch -source ..\..\scripts\build_hx7a75c.tcl
```

需要采集 UART、启动、停止和 ROB 活动时，构建 ILA 版。

```powershell
vivado -mode batch -source ..\..\scripts\build_hx7a75c.tcl -tclargs ila
```

成功后应检查下面三个文件。

| 文件 | 含义 |
| --- | --- |
| `timing.rpt` | 最大与最小时序路径，脚本已拒绝负裕量构建 |
| `utilization.rpt` | LUT、触发器、BRAM、DSP 和调试资源使用量 |
| `drc.rpt` | 设计规则检查结果 |

构建完成后执行 `Pop-Location` 回到仓库根目录，再配置普通位流。`program_hx7a75c.tcl` 会先确认当前 JTAG 链中恰有一个 XC7A75T，再写入配置 SRAM。

```powershell
vivado -mode batch -source scripts\program_hx7a75c.tcl -tclargs build\hx7a75c_manual\fpga_cpu_advanced_hx7a75c.bit
```

USB-UART 程序装载不在该步骤进行。配置成功后，使用 [主机工具](../host/README.md) 的 GUI 或命令行连接到板上 UART，以 `HELLO → BEGIN_LOAD → WRITE_BLOCK → END_LOAD → RUN` 顺序装载并运行应用。

## ILA 调试

ILA 只存在于传入 `ila` 参数的构建。它使用一个 AMD/Xilinx ILA v6.2 实例，Vivado 自动加入对应的 Debug Hub。普通版不含这两个调试 IP。

| 资源 | 实现 | 用途 |
| --- | --- | --- |
| `bench_ila` | ILA v6.2，8192 深度，50 MHz 采样 | 捕获 UART、启动与停止、微地址 CAR、CBR 操作类型、流水线和选定的 ROB 活动 |
| Debug Hub | Vivado 自动生成的 `xsdbm:3.0` | 将 ILA 连接到 JTAG |
| `.ltx` | Vivado 探针映射文件 | 让 Hardware Manager 将采样位解释为有名称的信号 |

从同一次 ILA 构建中取出配套的位流与 `.ltx`。采集命令示例见下方，CSV 和日志会复制到 `build/hx7a75c_manual`。

```powershell
.\scripts\capture_hx7a75c.ps1 -Port COM3 -OutputDir build/hx7a75c_manual
```

采集过程中，Tcl 先布置触发器，再写入 `.request`。PowerShell 看到请求后调用 `tests/board_regression.py` 经 UART 发送测试程序，写回 `.done`，最后 Tcl 上传 ILA 数据。该握手让测试刺激发生在触发器已生效之后。

## 资源布局和 IP 核

综合器将自研 RTL 映射到器件资源。除 ILA 及其 Debug Hub 外，本项目没有通过 IP Catalog 添加 CPU、UART、存储器或乘法器 IP。

| 功能 | FPGA 资源和来源 |
| --- | --- |
| 指令译码、寄存器重命名、ROB、调度与控制 | 手写 RTL 映射为 LUT、触发器和进位链 |
| 主存 | 顶层双端口存储器 RTL 推断为 RAMB36E1。HX7A75C 构建使用 32 块 |
| UART 接收缓存 | `image_loader` 的帧缓存 RTL 推断为 RAMB18E1 |
| 有符号乘法 | 高级核中的乘法表达式映射为一个 DSP48E1 |
| 时钟 | 板载晶振进入 FPGA 后通过 BUFG 分发 |
| ILA 调试版额外资源 | 6 块 RAMB36E1 用于 ILA 采样缓冲 |

实板运行与采样记录见 [HX7A75C_REGRESSION.md](../docs/HX7A75C_REGRESSION.md)。

## 维护约定

- 修改顶层端口时，同时更新两个 XDC、`fpga_cpu_top.sv` 和本目录说明。
- 改动参与构建的 RTL 后，Navigator 位流的 `manifest.json` 将失效。先重新运行 `build_7020.ps1`，再运行 `package_7020.py`。
- 改动 UART、启动、停止、流水线状态或 ROB 名称后，检查 [hx7a75c_ila.tcl](hx7a75c_ila.tcl) 中的探针候选名，再重新构建 ILA 位流和 `.ltx`。
- 不将 `build/`、Vivado 工程缓存、`xsim.dir` 或 Python 缓存提交到仓库。交付物应由脚本在干净目录再生。
