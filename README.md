# fpga_cpu · 在 FPGA 上运行自己的 16 位程序

这个项目把一台小型计算机从指令集做到上位机。用汇编或受限的 C++ 语法写一个函数，电脑把它编译成机器码，通过串口发到 HX7A75C 开发板。板上的 CPU 从片上内存执行程序，电脑读回结果、程序计数器和运行统计。

从 [求和程序](examples/sum_1_100.cpp) 开始，第一次运行只需要 Python。想研究控制器，可以逐拍跟踪课程核的微程序。想研究乱序执行，可以在高级核里观察一条独立的加载指令如何越过等待中的乘法。

## 用 Vivado 查看硬件

Windows 上双击 [Open_HX7A75C.cmd](vivado/Open_HX7A75C.cmd)，打开 [Vivado 2025.2 工程](vivado/hx7a75c/fpga_cpu_advanced_hx7a75c.xpr)。在 Sources 的 Hierarchy 视图展开 `fpga_cpu_top → advanced.core → frontend` 可查看控制存储器与微入口译码器。调度器 `scheduler` 与运算单元 `alu` 位于 `frontend` 同级。工程引用本仓库的 RTL，修改后无需重新导入。

[微地址和控制字表](rtl/advanced/README.md#微程序控制器) · [工程与仿真集操作](scripts/README.md#标准-vivado-工程) · [讲义原始求和示例](examples/course_sum.asm)

## 快速开始

在仓库根目录打开 PowerShell。以下命令使用 Python 3.10 或更新版本，离线示例只依赖标准库。

```powershell
New-Item -ItemType Directory -Force build/demo | Out-Null
python compiler/fpga_cc.py examples/sum_1_100.cpp --profile advanced -o build/demo/sum
python model/fpga_sim.py build/demo/sum.manifest.json
```

输出中应有 `"acc": 5050`、`"halted": true` 和 `"fault": null`。改动示例中的初值后，重新执行编译和模拟两条命令即可。模型按指令计步，板上的 `cycles` 按时钟计数。

| 生成文件 | 用途 |
| --- | --- |
| `sum.asm` | 对照源程序查看每个循环、变量和临时值 |
| `sum.manifest.json` | 查找入口、符号地址、配置和镜像校验值 |
| `sum.bin` | 保存发往开发板的指令和数据，与清单放在同一目录 |
| `sum.mem`、`sum.coe` | 为仿真和存储器初始化提供文本格式 |

### 在 HX7A75C 上运行

连接开发板电源和 JTAG 后，双击 [Program_HX7A75C.cmd](Program_HX7A75C.cmd) 即可配置 FPGA。脚本使用 `build/hx7a75c_micro/` 中的高级核调试位流。烧写结束后窗口会保留 Vivado 输出。JTAG 配置断电后失效。

1. 按 [构建指南](scripts/README.md) 生成高级核位流，通过 JTAG 配置 FPGA。更换应用程序时只需重新发送程序镜像。
2. 连接板载 USB-UART，安装串口依赖并启动 [上位机](host/README.md)。

```powershell
python -m pip install -r host/requirements.txt
python host/fpga_gui.py
```

3. 在上位机中选择板卡串口，点击“运行累加”。界面会自动编译、下载并启动程序。程序结束时检查 ACC 是否为 5050。

也可以关闭图形界面，用下面的命令复用离线示例。将 `COM3` 换成实际串口，若要用板上 KEY2 启动，在 load 成功后按键并跳过 run 命令。等状态变为 `5`（DONE）后读取结果。

```powershell
python host/fpga_host.py --port COM3 load build/demo/sum.manifest.json
python host/fpga_host.py --port COM3 run
python host/fpga_host.py --port COM3 status
python host/fpga_host.py --port COM3 result
```

## 系统设计

```mermaid
flowchart LR
    S["C++ 子集"] --> C["编译器"]
    C --> A["汇编器"]
    ASM["汇编源码"] --> A
    A --> I["程序镜像"]
    I --> R["Python 参考模型"]
    I --> H["上位机"]
    subgraph FPGA["HX7A75C"]
        U["UART"] <--> L["加载器"]
        L <-->|"装载与校验 · B 口"| M["双端口主存"]
        M -->|"取指 · A 口"| P["CPU"]
        P <-->|"数据读写 · B 口"| M
        L -->|"启动与停止"| P
        P -->|"寄存器与计数器"| L
        K["按键"] --> L
        L --> D["状态 LED"]
    end
    H <-->|"115200 8N1"| U
```

指令和数据放在同一块内存。下载时加载器占用 B 口，逐字写入并回读校验。运行时 B 口交给 CPU 访问变量，A 口可以同时取指。这样，计算期间无需电脑持续发送指令，也无需外接 DDR。

### 两种 CPU 配置

| 特性 | `course` 课程核 | `advanced` 高级核 |
| --- | --- | --- |
| 控制方式 | 微地址寄存器 CAR 选择下一步寄存器操作 | CAR、CM 和 CBR 控制前端，8 项重排序缓冲区（Reorder Buffer，ROB）跟踪在途指令 |
| 执行顺序 | 按微程序逐条执行 | 按序分配，乱序发射，按序提交 |
| 寻址 | 8 位字地址，256 个字 | 16 位字地址，普通程序可用 65,520 个字 |
| 编码 | 一条指令占一个字 | 兼容基础编码，扩展指令占两个字 |

顶层参数 `ADVANCED` 在综合时选择一个核。HX7A75C 的构建脚本选择高级核。命令行编译器默认选择课程核，因此示例显式传入 `--profile advanced`。上位机下载前会核对配置。

### 高级核架构图

[CPU 总体架构图](docs/cpu-architecture.svg) · [微程序控制器图](docs/micro-controller.svg)

## CPU 逻辑寄存器速查

**ROB（Reorder Buffer，重排序缓冲区）** 用 8 个槽位按程序顺序记录在途指令。后面的独立指令可以先算完，结果先放在自己的槽位里。只有轮到队首提交时，结果才更新 ACC 或 MR。例如，连续两条指令都写 ACC 时，ROB 分别保存两个版本，重命名表记录后续指令应读取哪一个版本。

下表按 RTL 中跨时钟保存的状态列出两个核的寄存器。同一行列出多个名称时，位宽按名称顺序给出。地址以 16 位字为单位。核外的主存、串口和下载器见[模块设计](#模块设计)。

### 运算、取指与运行状态

| 名称 | 高级核 RTL | 课程核 RTL | 位宽（高级 / 课程） | 用途 |
| --- | --- | --- | --- | --- |
| ACC 累加器 | `acc` | `acc_r` | 16 / 16 | 保存运算结果，也是多数运算的隐含输入。乘法写入积的低 16 位 |
| MR 乘积高位寄存器 | `mr` | `mr_r` | 16 / 16 | 保存有符号乘积的高 16 位，与 ACC 拼成 32 位乘积 |
| PC 程序计数器 | `pc` | `pc_r` | 16 / 8 | 高级核提交时更新为下一条指令地址，课程核在取指和跳转过程中更新 |
| MAR 存储器地址寄存器 | `mar` | `mar_r` | 16 / 8 | 高级核保存取指地址，数据访问另用 mem_addr。课程核还用它给出操作数地址 |
| MBR 存储器缓冲寄存器 | `mbr` | `mbr_r` | 16 / 16 | 暂存从主存取回的指令首字 |
| IR 指令寄存器 | `ir` | `ir_r` | 8 / 8 | 保存指令首字的高 8 位操作码，供微程序分派 |
| BR 操作数缓冲寄存器 | `rob_mem_val[i]` | `br_r` | 16 / 16 | 暂存主存读出的操作数。高级核每个 ROB 槽各有一份 |
| CAR 微地址寄存器 | `car` | `car` | 5 / 5 | 选择控制存储器中的当前微指令 |
| 运行状态 | `running`、`done`、`fault` | 同名 | 各 1 / 各 1 | 分别指示正在运行、正常结束或停止、执行故障 |
| 统计计数器 | `cycles`、`retired` | 同名 | 各 32 / 各 32 | 分别累计本次运行的时钟周期数和已完成提交的指令数 |
| 启动采样 | — | `start_q` | — / 1 | 保存上一拍的启动电平，用于检测上升沿 |

### 高级核微程序前端

[前端源码](rtl/advanced/micro_frontend.sv) · [微地址表](rtl/advanced/README.md) · [课程核源码](rtl/course/cpu_course.v)

CM（Control Memory）是控制存储器。高级核将微指令中的 13 位执行控制字段锁存到 CBR（Control Buffer Register，微指令缓冲寄存器），另用一位标记有效性。ROB 暂时无法接收时，CBR 保持内容。课程核直接组合译码，`uop`、`next_kind` 和 `next_target` 没有独立的时钟寄存器。

| RTL 名称 | 位宽 | 用途 |
| --- | --- | --- |
| `arg`、`next_pc` | 各 16 | 保存零扩展的短操作数或完整扩展字，以及顺序执行的下一条指令地址 |
| `fetch_pending`、`decode_pending` | 各 1 | 标记取指尚未结束、译码结果尚未交给后端 |
| `cbr_valid`、`cbr_fault` | 各 1 | 标记控制字段有效、当前指令需要报错 |
| `cbr_kind`、`cbr_src_sel` | 5、2 | 指定操作类型和源寄存器选择 |
| `cbr_mem_need` | 1 | 指示需要从数据端口读取操作数或间接地址 |
| `cbr_write_acc`、`cbr_write_mr` | 各 1 | 指定结果是否写入 ACC、MR |
| `cbr_front_block`、`cbr_front_stop` | 各 1 | 指示分配后暂停取指等待分支、停止继续取指 |
| `front_block`、`front_stop` | 各 1 | 后端保存的分支等待、停机排空状态 |

### 高级核重命名和乱序执行

[后端源码](rtl/advanced/cpu_advanced.sv) · [调度器与运算单元](rtl/advanced/execution.sv)

RAT（Register Alias Table，寄存器重命名表）为 ACC 和 MR 各保存一个最新生产者标签。4 位标签由 1 位代际号和 3 位槽号组成，用于区分同一槽位前后两次分配。下表中 `rob_kind` 至 `rob_next_pc` 均为 8 项数组，位宽按单槽计算。

| RTL 名称 | 位宽 | 用途 |
| --- | --- | --- |
| `rat_acc_valid`、`rat_mr_valid` | 各 1 | 指示对应寄存器是否有尚未提交的最新版本 |
| `rat_acc_tag`、`rat_mr_tag` | 各 4 | 指向产生该版本的 ROB 槽 |
| `rob_head`、`rob_tail`、`rob_count` | 3、3、4 | 分别保存提交槽号、下一分配槽号、已占用槽数 |
| `issue_rr` | 3 | 下一轮发射仲裁的起始槽号 |
| `rob_kind`、`rob_valid`、`rob_gen` | 5、1、1 | 保存操作类型、槽位占用标志和代际号 |
| `rob_exec_started`、`rob_complete` | 各 1 | 标记已经发射、已经完成，避免重复执行 |
| `rob_src_wait`、`rob_src_tag` | 1、4 | 指示源数据是否仍在等待，以及等待哪个生产者 |
| `rob_src_is_mr`、`rob_src_val` | 1、16 | 选择生产者的 MR 或 ACC 结果，保存就绪的源值 |
| `rob_addr`、`rob_mem_val` | 各 16 | 保存地址或立即数，以及从主存读回的操作数。间接寻址时地址更新为有效地址 |
| `rob_mem_need`、`rob_mem_issued`、`rob_mem_done` | 各 1 | 标记需要读存储器、请求已发出、读取已完成 |
| `rob_mem_phase` | 1 | 区分间接寻址的取指针阶段和有效地址阶段 |
| `rob_writes_acc`、`rob_writes_mr` | 各 1 | 指示提交时需要更新的目的寄存器 |
| `rob_result_acc`、`rob_result_mr` | 各 16 | 暂存待提交结果，供后续依赖指令提前读取 |
| `rob_branch_taken`、`rob_next_pc` | 1、16 | 保存是否跳转和顺序下一地址，跳转目标取自 rob_addr |
| `mem_busy`、`mem_is_store` | 各 1 | 标记数据端口占用和写操作 |
| `mem_idx`、`mem_addr`、`mem_wait` | 3、16、2 | 保存访存所属槽号、访问地址和读等待计数 |
| `mul_busy`、`mul_idx`、`mul_count`、`mul_product` | 1、3、4、32 | 保存乘法器占用状态、结果所属槽号、剩余等待计数和有符号乘积 |

## 模块设计

| 想了解的内容 | 阅读入口 | 从哪里开始看代码 |
| --- | --- | --- |
| 高级核如何取指、分派和锁存微指令 | [微程序控制器](rtl/advanced/README.md#微程序控制器) | [微定序器](rtl/advanced/micro_frontend.sv)、[控制存储器](rtl/advanced/control_store.sv) |
| 一条 ADD 如何分拍执行 | [课程核与微地址表](rtl/course/README.md) | [cpu_course.v](rtl/course/cpu_course.v) |
| 同时有多条指令写 ACC 时，下一条该读谁 | [高级核与调度](rtl/advanced/README.md) | [cpu_advanced.sv](rtl/advanced/cpu_advanced.sv) |
| 时钟、存储器、按键和 LED 如何连接 | [板级系统](rtl/soc/README.md) | [fpga_cpu_top.sv](rtl/soc/fpga_cpu_top.sv) |
| 串口字节如何写进主存 | [UART 与加载器](rtl/soc/uart/README.md) | [image_loader.sv](rtl/soc/image_loader.sv) |
| 循环怎样变成跳转，标签怎样变成地址 | [编译器与汇编器](compiler/README.md) | [restricted_cpp.py](compiler/fpga_cpu_compiler/restricted_cpp.py) |
| 如何加载自己的程序或接入另一个客户端 | [上位机](host/README.md) | [client.py](host/fpga_cpu_host/client.py) |
| 如何仿真、生成位流、使用 ILA | [构建与调试](scripts/README.md) | [run_sim.ps1](scripts/run_sim.ps1)、[板卡构建脚本](scripts/build_hx7a75c.tcl) |

## 跟踪一次求和

打开刚才生成的 `sum.asm` 和清单。以下地址来自原始示例的高级配置，修改源程序后可在清单的 `symbols` 中查找新地址。

1. **初始化**。镜像开头是 `8200 0067 8100 0066`。CPU 把地址 `0x0067` 的常量 0 读入累加器 ACC，再写到 `0x0066` 的变量 sum。接下来把 i 初始化为 100。
2. **循环**。每轮读取 sum 和 i，在 ACC 里完成加法，把结果写回 sum，再把 i 减一。前两轮结束后 sum 依次为 100、199。最后一轮加 0，i 减为 `0xFFFF`，按有符号数解释为 −1，循环退出。
3. **返回**。`LOAD16` 将 sum 读回 ACC，随后执行 `HALT`。上位机发出 RESULT，加载器把 ACC 的低字节 `BA` 和高字节 `13` 放入响应。电脑按小端序还原出 `0x13BA`，即 5050。

[总体设计](docs/DESIGN.md) 按这条路径展开，包含内存布局、数据依赖和调试方法。

## 修改与验证

```powershell
python -m unittest discover -s tests -p "host_test_*.py"
python host/fpga_host.py selftest
```

装有 Vivado 的环境可继续运行 `./scripts/run_sim.ps1 -Suite advanced`。脚本默认路径与本机不同时，通过 `-VivadoBin` 指定 Vivado 的 bin 目录。完整用例选择见 [验证指南](docs/VERIFICATION_PLAN.md)。

- **修改指令**时，同步更新 [编码表](docs/ISA_MICROCODE.md)、汇编器、参考模型和对应的 CPU 译码，再运行差分测试。
- **修改串口协议**时，对照 [字节格式](docs/WIRE_V1.md) 和 [会话流程](docs/SERIAL_BOARD.md)，同时测试客户端与加载器。
- **更换板卡**时，从 [引脚约束](boards/hx7a75c.xdc) 和构建脚本开始。主板使用 Artix-7、50 MHz 时钟、BRAM 主存和 DSP 乘法器。调试位流额外使用 ILA 与 Debug Hub。

## 参考资料

[语言与镜像约定](docs/TOOLCHAIN.md) · [需求来源](docs/REQUIREMENTS_SOURCES.md) · [HX7A75C 实板记录](docs/HX7A75C_REGRESSION.md) · [领航者 7020 适配](docs/NAVIGATOR7020.md) · [7020 早期验证记录](docs/PREBOARD.md)
