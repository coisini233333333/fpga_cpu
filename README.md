# FPGA 课程微程序 CPU

HX7A75C 上的 16 位累加器 CPU。上位机把汇编或受限 C++ 编译成镜像，通过 UART 写入 FPGA 主存。课程核用控制存储器驱动取指、译码、访存和执行。上位机支持按微操作或按机器指令步进，板上数码管显示 ACC。

## 1. 定义

主存为 256 个 16 位字，地址为 `00H–FFH`。指令一字，高 8 位是操作码，低 8 位通常是地址。镜像从零地址连续写入，`entry` 指定初始 PC，`limit` 是镜像字数及取指排他上界。

### 寄存器

| 名称 | RTL | 位宽 | 用途 |
| --- | --- | ---: | --- |
| ACC | `acc_r` | 16 | 累加器。保存加载、算术逻辑和移位结果，以及乘积低半字 |
| MR | `mr_r` | 16 | 乘积高半字，与 ACC 组成 32 位有符号乘积 |
| PC | `pc_r` | 8 | 程序字地址。译码时加一，跳转时装目标地址 |
| MAR | `mar_r` | 8 | 取指阶段保存 PC，译码后保存指令低字节，供数据口访存 |
| MBR | `mbr_r` | 16 | 主存 A 口读回的机器指令 |
| IR | `ir_r` | 8 | 已译码的操作码，也供数据读完成后选择执行入口 |
| BR | `br_r` | 16 | 从主存 B 口锁存的操作数 |
| CAR | `car` | 5 | 下一拍要执行的控制存储器行地址 |
| 运行状态 | `running`、`done`、`fault` | 各 1 | 执行中、正常结束或停止、发生故障 |
| 计数器 | `cycles`、`retired` | 各 32 | 已执行的微周期数、已完成的机器指令数 |

### 控制字和微操作

控制存储器是 [cpu_course.v](rtl/course/cpu_course.v) 中由 `case (car)` 实现的组合 ROM。控制字分为 `uop[5:0]`、`next_kind[1:0]` 和 `next_target[4:0]`，逻辑宽度 13 位。时钟上升沿执行当前微操作并更新 CAR。

| CAR（十六进制） | uop（十进制） | 微操作 | 本拍动作 | 后继 |
| --- | ---: | --- | --- | --- |
| `00` | 0 | `U_FETCH_ADDR` | MAR ← PC。检查取指边界 | `01` 或故障 |
| `01` | 1 | `U_FETCH_MBR` | MBR ← 主存 A 口返回值 | `02` |
| `02` | 2 | `U_DECODE` | IR ← MBR 高字节，MAR ← 低字节，PC ← PC+1 | 按操作码分派 |
| `04` | 3 | `U_DATA_REQ` | 等待主存 B 口同步读 | `05` |
| `05` | 4 | `U_BR_FROM_DQ` | BR ← B 口返回值 | 按 IR 进入执行行 |
| `06` | 5 | `U_LOAD` | ACC ← BR | `00` |
| `07` | 6 | `U_ADD` | ACC ← ACC + BR | `00` |
| `08` | 7 | `U_SUB` | ACC ← ACC − BR | `00` |
| `09` | 8 | `U_MPY` | MR:ACC ← 有符号 ACC × BR | `00` |
| `0A` | 9 | `U_AND` | ACC ← ACC AND BR | `00` |
| `0B` | 10 | `U_OR` | ACC ← ACC OR BR | `00` |
| `0C` | 11 | `U_NOT` | ACC ← NOT BR | `00` |
| `0D` | 12 | `U_SHIFTR` | ACC 逻辑右移一位，补零 | `00` 或故障 |
| `0E` | 13 | `U_SHIFTL` | ACC 逻辑左移一位，截断高位 | `00` 或故障 |
| `0F` | 14 | `U_STORE` | M[MAR] ← ACC | `00` |
| `10` | 15 | `U_JMPGEZ` | ACC 非负时 PC ← MAR | `00` |
| `11` | 16 | `U_JMP` | PC ← MAR | `00` |
| `12` | 17 | `U_HALT` | 校验低字节，正常时停机并计入指令数 | `00` 或故障 |
| `13` | 18 | `U_FAULT` | 置故障并停止 CPU | 停机 |
| 其余 | 18 | 默认故障 | 未使用的微地址进入故障处理 | 停机 |

| next_kind | 含义 |
| ---: | --- |
| 0 | `NK_SEQ`，CAR 加一 |
| 1 | `NK_JUMP`，选择 `next_target` |
| 2 | `NK_DECODE`，用指令首字操作码分派 |
| 3 | `NK_AFTER_RD`，按 IR 选择访存类指令的执行行 |

例如 `ADD A3` 的机器码是 `03A3H`，CAR 走 `00 → 01 → 02 → 04 → 05 → 07 → 00`。前五步取指、译码、取操作数。第六步把加法结果写入 ACC，`retired` 加一。完整操作码列表见 [课程核说明](rtl/course/README.md)。

### 动作信号与课件对照

CAR 表按微地址列出控制存储器的各行。下表按**动作**列出课件 `C0–C10` 与本核 RTL 的对应关系。课件编号用于对照。本核用 `uop` 选择寄存器传送或运算，用 `next_kind` 和 `next_target` 控制 CAR。同一个 `U_DECODE` 会在同一拍触发多个寄存器动作。

| 课件编号 | 动作 | 本核实现 |
| --- | --- | --- |
| C0 | `CAR ← CAR + 1` | `NK_SEQ` 选择顺序后继。 |
| C1 | `CAR ← 目标微地址` | `NK_JUMP` 选择 `next_target`。译码和读数结束时，`NK_DECODE`、`NK_AFTER_RD` 对应按操作码分派。 |
| C2 | `CAR ← 0` | 指令正常完成时用 `NK_JUMP` 选择 `C_FETCH=00H`，复位时也直接装入 `00H`。 |
| C3 | `MBR ← 主存返回值` | `U_FETCH_MBR` 将主存 A 口返回的指令字 `iq` 写入 MBR。 |
| C4 | `IR ← MBR[15:8]` | `U_DECODE` 锁存操作码。 |
| C5 | `MAR ← MBR[7:0]` | `U_DECODE` 锁存指令低字节，供数据访存或跳转使用。 |
| C6 | `PC ← PC + 1` | `U_DECODE` 同拍推进顺序取指地址。 |
| C7 | `BR ← 操作数` | `U_BR_FROM_DQ` 将主存 **B 口**返回值 `dq` 直接写入 BR。课件示例经 MBR 中转。 |
| C8 | `ACC ← 0` | 核复位或启动新程序时直接清零。执行 LOAD 时直接写入 BR 的值。 |
| C9 | `ACC ← ACC + BR` | `U_ADD` 写入加法结果，保留低 16 位。 |
| C10 | `MAR ← PC` | `U_FETCH_ADDR` 在开始取指时保存 PC，此时主存 A 口地址也选择 PC。 |

例如 LOAD 经过 `00 → 01 → 02 → 04 → 05 → 06`。在 `02H`，C4、C5、C6 对应的三个动作同拍发生。在 `05H`，BR 锁存 B 口返回值。在 `06H`，`U_LOAD` 执行 `ACC ← BR` 并让 CAR 回到 `00H`。SUB、移位、STORE 等其余课程核动作见上方微操作表。

#### 课件截图未单列的动作

截图是 LOAD 的部分控制信号示例。下面这些动作在本核中已有定义，分别用于适配同步主存、直接写回或处理其他指令。编码仍使用已有的 `uop` 和后继字段。

| RTL 条件或微操作 | 为什么需要 |
| --- | --- |
| `U_DATA_REQ`（CAR=`04H`） | 译码的时钟沿才把操作数地址写入 MAR。需要留一拍让同步 B 口采样新地址，然后在 `05H` 把返回值锁进 BR。 |
| `U_LOAD`（CAR=`06H`） | LOAD 直接执行 `ACC ← BR`，让 ACC 在一拍内得到读回值。 |
| `U_SUB`、`U_MPY`、逻辑与移位操作 | 为相应课程指令产生运算结果。乘法还同时更新 MR，保存乘积高半字。 |
| `U_STORE`、`U_JMPGEZ`、`U_JMP`、`U_HALT` | 分别写主存、更新跳转地址或停机。STORE 的写使能还要同时满足 CPU 正在运行且本拍获准执行，防止暂停在 STORE 时反复写入。 |
| `U_FAULT` | 未定义的操作码或微地址进入故障处理，避免继续执行错误的控制动作。 |

`U_BR_FROM_DQ` 是 C7 在双端口主存上的对应实现。它直接把 B 口的操作数送到 BR，MBR 用于保存指令字。

## 2. 上位机

接上 JTAG 后双击 [烧写脚本](Program_HX7A75C.cmd)，再双击 [启动上位机](host/启动上位机.cmd)。在上位机选择串口和内置样例，或者打开 `.asm` / `.cpp` 文件。新版课程核通过 HELLO 报告调试能力，Watch 展开后程序装载并停在首个微操作之前。

| 控件 | 动作 |
| --- | --- |
| 微操作步进 | 放行一个 CPU 时钟沿，返回 CAR、BR、ACC 等快照 |
| 指令步进 | 从当前位置执行到下一条机器指令完成。如果停在指令中间，本次只执行该指令的剩余微操作 |
| 运行到结束 | 恢复连续运行，停机后返回结果 |
| 板上 KEY2 | 调试暂停时推进一个微操作 |
| SW6 拨上 | 数码管左四位显示 ACC 的十六进制值 |

现在指令显示助记符和机器码。微操作栏显示下一拍的 CAR、步骤和动作。在指令步进后，正常情况下停在 `CAR=00H` 的边界。遇到 HALT 或故障则停机。命令行用法见 [上位机说明](host/README.md)。

## 3. 加载器与 CPU

- [fpga_cpu_top.sv](rtl/soc/fpga_cpu_top.sv) 实例化课程 CPU、UART 和加载器。双端口主存 A 口供 CPU 取指，B 口运行期间给 CPU，停机时给加载器。
- [image_loader.sv](rtl/soc/image_loader.sv) 实现 UART 装载、CRC 回读校验、执行控制和串口快照。[协议与字段布局](docs/WIRE_V1.md)。
- [cpu_course.v](rtl/course/cpu_course.v) 使用统一的时钟使能推进微操作。指令步进开始时保存 `retired`，当计数变化或 CPU 停机便撤销使能。主存写使能也受该使能控制。
- [hx7a75c.xdc](boards/hx7a75c.xdc) 约束 50 MHz 时钟、JTAG 配置后使用的板级 I/O、UART、按键和数码管。

## 4. Vivado 与验证

双击 [打开 Vivado](vivado/Open_HX7A75C.cmd) 加载 [课程核工程](vivado/hx7a75c/fpga_cpu_course_hx7a75c.xpr)。综合顶层为 `fpga_cpu_top`。行为仿真可选择 `sim_1`、`sim_course_isa` 或 `sim_serial_course`。

```powershell
./scripts/run_sim.ps1 -Suite course
./scripts/run_sim.ps1 -Suite isa_course
./scripts/run_sim.ps1 -Suite serial_course
./scripts/run_acceptance_wave.ps1
```

验收波形使用 [课程求和程序](examples/course_sum.asm)。正常结束时应观察到 712 条指令完成，`M[A4H]=13BAH`（5050），ACC 为最后一次递减产生的 `FFFFH`。上位机的 C++ 求和样例在结束前重新装载 sum，因此最终 ACC 为 `13BAH`。

本地验收产物为 [波形 WDB](build/course_verification/acceptance_sum.wdb) 和 [波形布局 WCFG](build/course_verification/acceptance_sum.wcfg)。生成的课程核位流位于 `build/hx7a75c_course/fpga_cpu_course_hx7a75c.bit`。
