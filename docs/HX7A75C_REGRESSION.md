# HX7A75C 高级核实板回归

[项目首页](../README.md) · [位流构建与 ILA 配置](../scripts/README.md) · [回归程序](../tests/board_regression.py) · [采样检查](../tests/check_ila_capture.py)

目标器件为 `xc7a75tfgg484-2`，CPU 时钟为 50 MHz，UART 为 115200 baud（8N1）。采样版位流与同名 `.ltx` 必须配套使用。构建时在 ASCII 路径下运行 `vivado -mode batch -source scripts/build_hx7a75c.tcl -tclargs ila`。

## 2026-12-14 微程序高级核

本次通过 JTAG 加载调试位流，COM3 回归通过 37/37 项。工程本地的 `build/hx7a75c_micro/` 保存了结果 `board.json`、波形 `reorder.csv` 和检查记录 `capture_checks.json`。位流 SHA-256 为 `805E0A95E947CD0F074A61A3964B4810A45AF8A65F07D7843B80BAEAB7567CC3`。

| 检查项 | 实板结果 |
| --- | --- |
| 微程序分派 | CAR 指令入口依次为 06、0C、0C、06、07、0B，对应 CBR 操作字段 02、08、08、02、03、07（十六进制） |
| 乱序发射 | 从 cpu_start 算起，后续独立 LOAD 在第 26 拍发射，较早的相关 MPY 在第 33 拍发射，相差 140 ns |
| 串口 | 收发起始位均为 8680 ns，首字节均为 03 |
| 停机 | STOP 后 40 ns 出现 done，60 ns 后运行灯信号关闭 |
| 布线后时序 | 50 MHz 下 WNS +6.088 ns，WHS +0.078 ns |

复采时将本次配套的 bit 和 ltx 放入独立目录，按[采集脚本说明](../scripts/README.md)指定输出路径，保留原始记录。

## STOP 回归

旧版收到 STOP 时请求前端停止接收新指令，但 `decode_pending` 仍可能为 1。若这时 CPU 正在执行无限跳转，取指也可能继续写入待解码标志。此时 ROB 即使已排空，停机条件仍无法满足。修复后，STOP 丢弃未进入 ROB 的取指与译码结果，已经进入 ROB 的指令继续按序提交。取指、译码和执行单元均排空后，板端报告 `STOPPED`。

`sim/tb_advanced.sv` 在循环的前 16 个时钟相位分别发出 STOP，并要求 CPU 在 64 个时钟内退出。板端脚本另外执行 12 次循环启停，核对 STOPPED 和计数值稳定，并在最后重新下载程序验证恢复。

## 板上执行

1. 将匹配的 `.bit` 与 `.ltx` 放入 `build/hx7a75c_regression`，从工程根目录运行 `powershell -File scripts/capture_hx7a75c.ps1 -Port COM3`，或在 PowerShell 中直接运行该脚本。它会在 ASCII 临时目录中启动 Vivado，同时从独立的 Python 进程发送串口命令，并将四份采样 CSV 保存到输出目录。
2. 板上保留同一位流，运行 `python tests/board_regression.py --port COM3 --report build/hx7a75c_regression/board.json`，核对寄存器、访存回读、条件跳转、非法指令与越界、CRC 错误、运行中复位、重复停止和重载结果。
3. 对照 ILA 波形核对 UART RX/TX 空闲高、起始位低和位宽约 8.68 µs，确认 `cpu_stop` 后取指和译码清空、`running` 拉低且 `done` 拉高。乱序用例检查年轻 LOAD 对应的 ROB[3] 发射先于依赖前一乘法的 ROB[2]，并核对 ACC = 12、提交数 = 6。

ILA 按 50 MHz 采样，每点间隔 20 ns，每次保存 8192 点（约 164 µs）。如需量出引脚高低电压、上升沿和过冲，需要在板上接地并用示波器探测 UART 的 W20（RX）与 W19（TX）所连的可接触测点。数字波形和物理电压应分别记录。

## 2026-12-08 实板记录

使用 COM3 和带 ILA 的高级 CPU 位流，SHA-256 为 `4AD2DE7B46954D1FF67B4F6471984F7EDEBD0D8AA3B1753EB1C00B28E9C47C1C`。30 项串口回归全部通过。最大镜像为 65,520 个 16 位字（131,040 字节），末地址 `0xFFEF` 写入和读回均为 `0xCAFE`。

| 采样 | 实测值 |
| --- | --- |
| UART RX / TX | 空闲高，起始位 8.680 µs，HELLO / ACK 首字节均为 `0x03` |
| STOP | `cpu_stop` 到 `done` 为 2 个时钟（40 ns），运行指示信号在第 3 个时钟拉低 |
| 乱序发射 | 从 `cpu_start` 起，年轻 LOAD 在第 22 个时钟发射，较老的依赖乘法在第 29 个时钟发射 |

本地运行产生的证据保存在 `build/hx7a75c_regression`。四份 CSV 可用 `python tests/check_ila_capture.py build/hx7a75c_regression` 重跑判定。实测覆盖串口启动与复位，实体按键和引脚电压留待人工台架测量。
