# 高级 CPU 核

[返回项目首页](../../README.md) · [课程微程序核](../course/README.md) · [板级 SoC](../soc/README.md) · [指令集说明](../../docs/ISA_MICROCODE.md) · [源代码](cpu_advanced.sv)

`cpu_advanced` 是本项目默认的 16 位教学 CPU。它保留课程累加器 ISA 的基本形式，并加入 16 位扩展操作数、同步块 RAM 接口、六段式前后端、8 项重排序缓冲区和动态乱序发射。模块本身没有 UART 或时钟管理，板级顶层负责这些工作。

## 快速定位

| 如果要做什么 | 从这里开始 |
| --- | --- |
| 修改指令的静态分类或长度 | `cpu_advanced_micro_dispatch` 与 `cpu_advanced_control_store` 和 `docs/ISA_MICROCODE.md` |
| 新增一种执行操作 | [操作编码](advanced_pkg.sv)、[CM](control_store.sv)、[ALU](execution.sv) 与提交逻辑 |
| 修改取指时序或 RAM 绑定 | `frontend` 的 MAR、MBR、CAR 和 [SoC RAM 说明](../soc/README.md) |
| 分析依赖、重命名和发射顺序 | `rob_*`、`rat_*`、`issue_rr` |
| 分析上板乱序样例 | [回归脚本](../../tests/board_regression.py) 和 [采样记录](../../docs/HX7A75C_REGRESSION.md) |

## 外部接口

| 信号组 | 信号 | 含义 |
| --- | --- | --- |
| 时钟与运行控制 | `clk`、`rst`、`start`、`stop` | `start` 用 `entry` 建立一次新运行。`stop` 停止继续取指，已进入 ROB 的指令排空后才置 `done`。 |
| 镜像边界 | `entry`、`limit` | 都是字地址。`limit=0` 表示由物理 RAM 上界约束。其余值限制可取指的镜像范围。 |
| 架构状态 | `running`、`done`、`fault`、`acc`、`mr`、`pc`、`cycles`、`retired` | 加载器和上位机通过 SoC 的状态寄存器读取这些值。`retired` 只统计按序提交的指令。 |
| 取指 RAM 端口 | `ia`、`iq` | CPU 将地址放到 `ia`，外部同步 RAM 在规定等待后以 `iq` 返回 16 位指令字。 |
| 数据 RAM 端口 | `da`、`dw`、`wd`、`dq` | `da` 是数据地址。`dw=1` 时在该时钟区间写入 `wd`。读数据由 `dq` 返回。 |

在 `fpga_cpu_top.sv` 中，`ia/iq` 连接 BRAM 的 A 口，`da/dw/wd/dq` 连接 B 口。下载程序时加载器占用 B 口，核心运行时才切换到 CPU。

## 指令格式与数据通路

主存以 16 位字组织，地址均为字地址。旧课程格式是一个字，`[15:8]` 是操作码，`[7:0]` 是地址。扩展格式使用指令表列出的 `0x8x` 和 `0x90–0x93` 操作码，首字的低 8 位必须为零，紧随的第二字保存完整 16 位地址或立即数。

| 指令类别 | 主要结果 | 数据来源 |
| --- | --- | --- |
| `LOAD`、`LDI`、逻辑和算术指令 | ACC | 主存、立即数或已绑定的 ACC 版本 |
| `MPY` | ACC 为低 16 位，MR 为高 16 位 | 已绑定 ACC 版本和主存操作数 |
| `STORE`、`STIND`、`STMR` | 主存 | 已绑定的 ACC 或 MR 版本 |
| `JMP`、`JMPGEZ` | PC | 目标地址与 ACC 符号位 |
| `HALT` | `done` | 在 ROB 队头提交后终止运行 |

完整助记符和编码以 [指令集说明](../../docs/ISA_MICROCODE.md) 为准。课程兼容指令可以直接在这个核心执行。编译器产生需要大地址或立即数时使用扩展编码。

## 微程序控制器

从 [Vivado 工程](../../vivado/hx7a75c/fpga_cpu_advanced_hx7a75c.xpr) 的 Sources 展开 `fpga_cpu_top → advanced.core → frontend`。在 [微定序器](micro_frontend.sv) 中，5 位 CAR 指向 [控制存储器 CM](control_store.sv) 的一行。CM 只接收微地址。`micro_dispatch` 把机器操作码映射到执行入口，CM 决定下一拍要做的寄存器传送、访存请求和结果去向。

```mermaid
flowchart LR
    CAR["CAR"] --> CM["CM · 32 × 21 位逻辑控制表"]
    CM -->|"微操作、默认后继"| SEQ["微定序器"]
    RAM["同步主存 A 口"] --> MBR --> IR
    MBR --> DISP["微入口译码"]
    IR --> DISP
    DISP --> SEQ --> CAR
    SEQ -->|"MAR"| RAM
    CM -->|"执行行锁存"| CBR["CBR"]
    CBR --> RAT["源版本绑定"] --> ROB["ROB"]
    ROB -->|"可接收"| SEQ
```

### 控制字

| 字段 | 位宽 | 作用 |
| --- | ---: | --- |
| `u_step` | 3 | 等待、锁存 MBR、译码、读取扩展字、锁存执行控制或分配 |
| `u_next` | 5 | 默认后继地址。译码、扩展取数、停顿及重定向时按条件选择 |
| `u_kind` | 5 | 后端操作类型，见 [advanced_pkg.sv](advanced_pkg.sv) |
| `u_src_sel` | 2 | 0 无寄存器源，1 读取 ACC 的当前版本，2 读取 MR 的当前版本 |
| `u_mem_need` | 1 | 申请数据读。直接 STORE 在队首写主存，不申请读 |
| `u_write_acc`、`u_write_mr` | 各 1 | 声明产生的寄存器版本 |
| `u_front_block`、`u_front_stop` | 各 1 | 等待分支提交，或停止接收后续指令 |
| `u_fault` | 1 | 产生故障并禁止分配 |

上表的 21 位指逻辑控制字段之和。公共行立即驱动前端的寄存器使能和后继选择。执行行将其中的 13 位操作、来源、访存、写入、分支和故障信息保存到控制缓冲寄存器 CBR，另用 `cbr_valid` 表示有效。后端忙时，CAR 停在 01，CBR 和操作数保持不变。后端接收条件是 ROB 未满，且本拍没有已完成的队首指令要提交。

### 公共微地址

以下均用十六进制。启动、普通指令成功分配或分支重定向时，MAR 已得到下一条机器指令的地址。

| CAR | 微操作 | 后继 |
| --- | --- | --- |
| 00 | 等待同步主存读出首字 | 02 |
| 02 | MBR ← iq | 16 |
| 16 | IR ← MBR 高字节，暂存低字节地址和后继 PC | 短指令转执行入口，宽指令将 MAR 加一转 03，非法转 1F |
| 03 | 等待同步主存读出第二字 | 04 |
| 04 | arg ← iq，更新顺序后继 PC，按已保存的 IR 分派 | 执行入口 |
| 01 | 按 CBR 建立 ROB 项，先读旧映射再分配新标签 | 后端忙则保持，否则回 00。分支等提交，HALT 等排空 |
| 1F | 将故障控制字送入 CBR | 01 拒绝入队并置 fault |
| 17–1E | 保留，默认产生故障控制字 | 01 |

### 每条指令对应的执行微地址

每个执行行都执行 `U_LATCH`，下一拍转 01。短地址和宽地址变体共用一个执行行。读主存的结果进入对应槽位的 `rob_mem_val`，发射时作为 ALU 的 BR 输入。

| CAR | 指令 | 寄存器源 | 数据操作 | 提交效果 |
| --- | --- | --- | --- | --- |
| 05 | STORE、STORE16 | ACC | 写 | M[地址] ← ACC |
| 06 | LOAD、LOAD16 | 无 | 读 | ACC ← BR |
| 07 | ADD、ADD16 | ACC | 读 | ACC ← ACC + BR |
| 08 | SUB、SUB16 | ACC | 读 | ACC ← ACC − BR |
| 09 | JMPGEZ、JMPGEZ16 | ACC | 无 | 按符号选择 PC |
| 0A | JMP、JMP16 | 无 | 无 | PC ← 目标 |
| 0B | HALT | 无 | 无 | 正常停止 |
| 0C | MPY、MPY16 | ACC | 读 | {MR, ACC} ← 有符号乘积 |
| 0D | AND、AND16 | ACC | 读 | ACC ← ACC 与 BR |
| 0E | OR、OR16 | ACC | 读 | ACC ← ACC 或 BR |
| 0F | NOT、NOT16 | 无 | 读 | ACC ← BR 取反 |
| 10、11 | SHIFTR、SHIFTL | ACC | 无 | 逻辑右移、左移一位 |
| 12 | LDI | 无 | 无 | ACC ← 立即数 |
| 13 | LDIND | 无 | 读指针、读数据 | ACC ← M[M[地址]] |
| 14 | STIND | ACC | 读指针、队首写 | M[M[地址]] ← ACC |
| 15 | STMR | MR | 队首写 | M[地址] ← MR |

### 在波形里跟踪 ADD

打开 [课程汇编示例](../../examples/course_sum.asm)，地址 05 的指令字是 `03A3`。从 `00 → 02 → 16 → 07 → 01` 依次观察 `frontend.mar`、`frontend.mbr`、`frontend.ir`、`cbr_kind` 和 `accept`。07 选择加法、ACC 源和主存读，01 将控制信息交给 ROB。数据 B 口读出 A3 后，只要旧 ACC 版本已就绪，调度器就能选择该项。加法结果先写入槽位，在队首提交到 ACC。下一条 STORE 才会把值写回 A4。

`ADD16` 的前端路径为 `00 → 02 → 16 → 03 → 04 → 07 → 01`。这里的五拍和七拍是无停顿时相邻指令的前端处理间隔。进入 ROB 后的等待、访存、执行和提交可以与下一条取指重叠。

### 和课程数据通路的对应

课程核的一套 BR 只服务一条指令。高级核允许八条在途指令，因此每个槽位分别保存读出的操作数和待提交的结果。重命名表只跟踪 ACC 和 MR 的最新生产者，程序看不到额外的通用寄存器。PC 与 MAR 扩展为 16 位，短地址零扩展，顺序 PC 在 00FF 后继续到 0100。独立的 [课程核](../course/README.md) 保留 8 位 PC 回绕和逐拍执行路径。

## 六段式执行流程

下面的阶段是功能划分。部分阶段在同一个时钟进程内更新，因此它们并非寄存器级完全隔离的六个模块。

| 阶段 | 主要状态 | 工作内容 |
| --- | --- | --- |
| Fetch | `frontend.mar`、`frontend.mbr` | 给同步 RAM 发出指令地址，等待返回。扩展指令再读取一个字。 |
| Decode | `frontend.ir`、CAR、CM、CBR | 验证编码长度，保存操作码、参数、原 PC 和顺序下一 PC。 |
| Rename | `rat_acc_*`、`rat_mr_*` | 将源 ACC/MR 绑定为当前值或 ROB 标签。随后将目的寄存器映射到新标签。 |
| Queue | `rob_tail`、`rob_count` | 按程序顺序分配 ROB 项，记录操作类别、操作数、内存需求和提交信息。 |
| Issue/Execute | `issue_rr`、`mem_*`、`mul_*` | 从整个 ROB 扫描已就绪项。普通运算立即写回 ROB，乘法等待固定延迟，内存请求由独立调度器发出。 |
| Commit | `rob_head` | 只允许队头改变 ACC、MR、PC 或主存。提交后释放该 ROB 项。 |

发射选择和算术运算见 [execution.sv](execution.sv)。ROB、重命名、访存及提交逻辑位于 [cpu_advanced.sv](cpu_advanced.sv)。

## ROB、重命名与乱序发射

### 每项保存的内容

ROB 深度固定为 8。`rob_kind` 表示操作类别，`rob_complete` 表示可以提交，`rob_exec_started` 表示已经交给执行资源。`rob_src_val` 保存已经就绪的源值，`rob_src_tag` 保存尚未就绪生产者的标签。`rob_result_acc` 和 `rob_result_mr` 保存尚未提交的结果。

标签为 `{generation,index}`。`index` 选择 8 个槽位之一，`generation` 每次重新使用同一槽位时翻转。消费者唤醒时同时检查 `rob_valid`、`rob_gen` 和 `rob_complete`，避免将旧指令的标签误认成新指令的结果。

### 两个寄存器的重命名表

`rat_acc_tag` 和 `rat_mr_tag` 是两个很小的寄存器别名表。分配一条新指令时，CPU 先记录它所读取的是哪一个 ACC 或 MR 版本，再更新其目的寄存器的映射。于是下面序列中的 `ADD e` 等待的是 `LOAD d` 产生的 ACC 版本，而不是前面的乘法版本。

```asm
LOAD a
MPY  b
MPY  c
LOAD d
ADD  e
HALT
```

真实依赖仍然等待，反依赖和输出依赖通过版本标签消除。该序列中，第二条乘法因等待前一乘法和乘法器而停留，年轻的 `LOAD d` 可以先读取数据并写回自己的 ROB 项。最终提交仍是 `LOAD a → MPY b → MPY c → LOAD d → ADD e → HALT`，因此软件可观察状态与顺序执行一致。

### 内存顺序

内存调度器按 ROB 年龄扫描读取请求。碰到未完成存储后，会阻止更年轻读取越过它。存储本身只在队头发起写请求。这个规则提供顺序一致的单核语义，也使实现保持适合课程展示的规模。

分支入队时设定 `front_block`，前端不继续读取分支后的指令。分支到达队头后决定目标并重启取指。该选择省去了预测器和错误路径恢复逻辑。

## 运行边界与异常

`RAM_LAST` 是 `16'hFFEF`。下载器也以此上界定义可写镜像区。以下情况会置 `fault` 并停止核心。

| 情况 | 检查位置 |
| --- | --- |
| 取指越过 `limit` 或可用 RAM | CAR 16 检查首字及扩展字边界 |
| 未定义操作码或扩展指令首字低字节非零 | 微入口译码与 CAR 16 |
| 移位或 HALT 携带非零操作数字段 | CAR 16 → 1F |
| 数据地址超过 `RAM_LAST` | 访存调度和间接寻址返回处理 |

`HALT` 是普通的 ROB 项。只有它成为已完成队头时，核心才置 `done`。因此先前已接受的指令一定已经按序提交。

## 修改后的检查清单

1. 若改动编码，更新 `cpu_advanced_micro_dispatch` 与 `cpu_advanced_control_store`、ROB 分配逻辑、[指令集说明](../../docs/ISA_MICROCODE.md) 和编译器/汇编器。
2. 运行 `scripts/run_sim.ps1`，至少覆盖 `sim/tb_advanced.sv` 与差分测试。
3. 修改 RAM、UART 或时钟相关代码后，重新运行板级构建和 `tests/board_regression.py`。
4. 对影响发射或提交顺序的修改，检查 `TRACE issue`、`TRACE memissue` 和 `TRACE retire` 的顺序。仿真时这些跟踪会启用，综合时自动排除。
