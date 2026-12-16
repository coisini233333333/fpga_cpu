# 板级系统与片上主存

[返回项目首页](../../README.md) · [UART 与装载器](uart/README.md) · [通信协议](../../docs/WIRE_V1.md) · [HX7A75C 约束](../../boards/hx7a75c.xdc)

这一层把 CPU 核接到 FPGA 板卡。它提供时钟、复位和按键处理，一块 CPU 与加载器共用的片上主存，以及 USB-UART 下载和结果读取的入口。CPU 核只通过 RAM 和运行控制信号与这一层协作，因此不需要关心程序从电脑还是按键启动。

## 系统数据流

```mermaid
flowchart LR
    PC["电脑端编译器 / 上位机"] -->|"USB-UART"| PHY["uart_phy\n字节收发"]
    PHY --> LOADER["image_loader\n帧解析、装载、控制"]
    LOADER -->|"空闲时 B 口"| RAM["16 位双端口 BRAM"]
    RAM -->|"A 口取指"| CPU["课程核或高级核"]
    CPU -->|"运行时 B 口"| RAM
    LOADER <-->|"启动、停止、状态快照"| CPU
    KEY["KEY2"] --> LOADER
    LOADER --> LED["LED 状态"]
```

一次运行会经过四步。

1. 上位机把镜像封装为 UART 帧。加载器使用 RAM B 口写入镜像，再逐字回读计算 CRC。
2. CRC 通过后进入 `ARMED`。上位机发送 `RUN` 或用户按下 KEY2，加载器发出一拍 `cpu_start`。
3. CPU 执行期间独占 RAM B 口完成数据访问。取指固定使用 A 口，因此取指可与数据访问并行。
4. CPU 停止后，加载器从 CPU 读取 ACC、MR、PC、周期数和提交数，上位机用 `RESULT` 或 `STATUS` 取回它们。

## 文件与阅读顺序

| 文件 | 责任 | 建议关注点 |
| --- | --- | --- |
| [fpga_cpu_top.sv](fpga_cpu_top.sv) | 顶层集成、复位释放、按键消抖、RAM 端口仲裁、LED | CPU 与加载器如何交接 B 口 |
| [image_loader.sv](image_loader.sv) | COBS 帧、CRC、镜像装载、回读校验、运行状态机、回复编码 | `phase` 和 `run_state` |
| [uart_phy.sv](uart_phy.sv) | 115200 8N1 逐位收发 | `rx_valid`、`tx_valid`、`tx_ready` 握手 |
| [uart/README.md](uart/README.md) | 串口帧、命令、错误码和完整握手 | 上位机接入 |

## 顶层接口和时钟

`fpga_cpu_top` 是 Vivado 综合顶层。HX7A75C 构建时，`sys_clk` 接收 50 MHz 板载时钟，`uart_rxd`、`uart_txd` 连接板载 FTDI，`key_n` 接 KEY2，`sys_rst_n` 接 KEY1。引脚、电平标准和时序约束见 [hx7a75c.xdc](../../boards/hx7a75c.xdc)。

外部复位可异步拉低。撤销复位时，`reset_release` 在 `sys_clk` 域中经过两级触发器，生成内部高有效 `rst`。UART RX 和按键也先同步。按键必须连续 `BUTTON_TICKS` 个时钟保持新电平才被采纳，默认约为 20 ms，确认按下时只生成一个 `button` 脉冲。

| 参数 | 默认值 | 用途 |
| --- | ---: | --- |
| `ADVANCED` | `1` | 选择高级核和 64K 字 RAM。`0` 选择课程核和 256 字 RAM |
| `CLK_HZ` | 50,000,000 | 用于 UART 分频和按键消抖 |
| `BAUD` | 115,200 | UART 波特率 |
| `BUTTON_TICKS` | `CLK_HZ/50` | 按键去抖稳定时间 |

## 双端口主存

RAM 的元素为 16 位字。程序地址、CPU 取指地址和数据地址均以字为单位。串口 `WRITE_BLOCK` 的偏移使用字节，加载器以低字节在前的顺序把每两个字节组合为一个 RAM 字。

| 端口 | 方向 | 正常使用者 | 用途 |
| --- | --- | --- | --- |
| A | `ia → iq` | CPU | 同步读，取指 |
| B | 地址、写数据、写使能、`dq` | CPU 运行时，加载器其他时间 | 同步读写，数据访存、镜像写入、CRC 回读、`READ_BLOCK` |

`running` 是 B 口所有权的唯一选择条件。运行时信号来自 CPU，其他状态来自加载器。因此下载器不会改写正在执行的程序数据。数组以 `ram_style="block"` 实现为 Block RAM。高级配置有 65,536 个 16 位字，部署到 HX7A75C 约占 32 个 RAMB36E1。加载器允许镜像最大 `0xFFF0` 个字，地址范围为 `0x0000` 到 `0xFFEF`。

## CPU profile

`generate` 在综合期实例化一个 CPU。两个核拥有相同板级端口，运行中不会切换。

| Profile | 实例 | 地址宽度 | 用途 |
| --- | --- | ---: | --- |
| `ADVANCED=0` | `cpu_course` | 8 位 | 课程微程序验收 |
| `ADVANCED=1` | `cpu_advanced` | 16 位 | 多级流水线和乱序执行 |

上位机启动时用 `HELLO` 查询 profile，再选择相应的指令编码和镜像上限。CPU 细节见 [课程核文档](../course/README.md) 和 [高级核文档](../advanced/README.md)。

## HX7A75C 引脚速查

| 信号 | 封装引脚 | 电平标准 | 用途 |
| --- | --- | --- | --- |
| `sys_clk` | Y18 | LVCMOS33 | 50 MHz，时钟周期 20 ns |
| `sys_rst_n`、`key_n` | E3、G4 | LVCMOS15 | KEY1 复位、KEY2 启动，均低有效 |
| `uart_rxd`、`uart_txd` | W20、W19 | LVCMOS33 | 从 FPGA 角度标记的接收端和发送端 |
| `led[0]`、`led[1]` | AA6、V7 | LVCMOS33 | 低位和高位状态指示 |

## 运行状态和 LED

`image_loader` 输出 `run_state`。`STATUS` 与 `RESULT` 返回相同的状态码和 CPU 快照。LED 仅用于就地提示，故障分析应读取 UART 回复。

| 状态码 | 名称 | 含义 | LED[1:0] |
| ---: | --- | --- | --- |
| 0 | `IDLE` | 无已验证镜像 | `00` |
| 1 | `LOADING` | 正在接收镜像 | `00` |
| 2 | `VERIFYING` | 正在回读 RAM 并计算 CRC | `00` |
| 3 | `ARMED` | 镜像有效，等待启动 | `01` |
| 4 | `RUNNING` | CPU 正在执行 | `01` |
| 5 | `DONE` | `HALT` 正常结束 | `10` |
| 6 | `FAULT` | CPU 报告执行异常 | `11` |
| 7 | `STOPPED` | STOP 后协作停止 | `00` |
| 8 | `ERROR` | 镜像校验失败 | `11` |

## 修改后验证

改动时钟或 UART 参数后，应重算 `uart_phy` 的 `TICKS` 并跑串口仿真。改动 RAM 宽度、深度或读延迟后，应同步修改 CPU、加载器和镜像上限，重点验证 `READ_WAIT` 的同步读对齐。改动控制路径后，至少验证 `BEGIN_LOAD → WRITE_BLOCK → END_LOAD → RUN → RESULT`，再验证重复帧、错误 CRC、STOP 和 RESET。

构建与仿真入口见 [scripts/README.md](../../scripts/README.md)，已完成的硬件回归见 [HX7A75C_REGRESSION.md](../../docs/HX7A75C_REGRESSION.md)。
