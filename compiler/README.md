# 编译器与汇编器

[返回项目首页](../README.md) · [接口与指令编码](../docs/ISA_MICROCODE.md) · [上位机下载流程](../host/README.md) · [ISA 参考模型](../model/reference.py)

本目录提供一条可重复的程序生成链路。它把教学用受限 C++ 或人工编写的汇编，转换为 FPGA CPU 主存中的 16 位机器字，并产生可由上位机发送的二进制镜像。它服务于项目的累加器 ISA，不尝试实现完整 C++ 标准或通用编译器。

```text
C++ 源码 ── fpga_cc.py ──> 可审阅 .asm ── assembler.py ──> .bin/.mem/.coe/.manifest.json
汇编源码 ── fpga_asm.py ────────────────────────────────────────┘
```

`.bin` 是 UART 下载的源数据。每个 16 位机器字按照低字节在前的顺序排列。`.manifest.json` 保存入口地址、镜像长度、CRC-32、符号地址与源文件摘要。`.mem` 适合仿真初始化，`.coe` 可用于需要 Xilinx COE 格式的流程。

## 快速开始

在仓库根目录执行以下命令。先创建输出目录，编译器会在其中写入中间汇编文件。

```powershell
New-Item -ItemType Directory -Force build | Out-Null
# 将受限 C++ 编译为高级 CPU 可下载镜像
python compiler/fpga_cc.py examples/sum_1_100.cpp --profile advanced -o build/sum

# 汇编人工编写的高级版程序
python compiler/fpga_asm.py examples/multiply.asm --profile advanced -o build/multiply

# 以独立 ISA 语义模型运行编译产物
python model/fpga_sim.py build/sum.manifest.json
```

累加示例结束后应显示 `acc: 5050`。该模型检查的是指令语义，RTL 的周期、流水线和乱序行为需要由 [sim/](../sim) 下的测试平台验证。

生成一个镜像会得到以下文件。

| 文件 | 读者和用途 |
| --- | --- |
| `sum.asm` | 人工检查源码到 ISA 的翻译结果 |
| `sum.bin` | 上位机 `LOAD` 命令发送给 FPGA 的小端字节流 |
| `sum.mem` | 每行一个机器字的仿真初始化文件 |
| `sum.coe` | Xilinx COE 初始化格式 |
| `sum.manifest.json` | 入口、长度、CRC、符号表及二进制文件名 |

## C++ 教学子集

入口必须是无参数的 `fpga_main()`，返回类型可以是 `int16_t`、`uint16_t` 或 `bool`。可声明局部变量，支持初始化、赋值、`++`、`--`、`if/else`、`while`、`for`、`break`、`continue` 和 `return`。表达式支持一元负号、按位取反、逻辑非、加减乘、位运算、比较、逻辑短路和移位。

```cpp
int16_t fpga_main() {
  int16_t total = 0;
  for (int16_t i = 1; i <= 10; i++) {
    total = total + i;
  }
  return total;
}
```

每个局部变量、常量和表达式临时结果都分配为主存中的一个 16 位字。表达式的当前值保存在 ACC。二元算术通常先把左右值写到临时字，再由 `ADD`、`SUB` 或 `MPY` 读取。布尔表达式生成 `0` 或 `1`，条件和循环通过标签与条件跳转实现。

机器整数始终按 16 位处理。`int16_t` 比较采用有符号规则，`uint16_t` 采用无符号规则。混用两者的比较会报错，编写程序时应让参与比较的变量使用相同类型。右移为逻辑右移，移位量必须是 0 到 15 的编译期常数。

当前前端不包含函数调用、数组、指针、结构体、递归、动态内存、浮点数、预处理器或标准库。它也不会对源程序做指令调度。高级 CPU 的依赖检查与动态发射属于硬件逻辑，见 [高级核说明](../rtl/advanced/README.md)。

## 汇编语言

汇编器支持标签、注释、`.entry`、`.org` 和 `.word`。注释可用 `;` 或 `#` 起始。标签的地址单位是 16 位字，`.org` 产生的空洞由零填充。第一遍计算地址和标签，第二遍解决符号引用并检查操作数范围。

课程版指令为一字格式，高字节为操作码，低字节是 8 位地址。高级核也接受基础指令。扩展指令占两个字，第一字高八位是操作码，低八位为零，第二个字携带 16 位操作数。高级版可使用的最大镜像字地址是 `0xFFEF`，其后的 16 个字地址保留。

```asm
; 将 6 乘以 5，ACC 最终为 30
.entry start
start:
  LOAD16 a
  MPY16 b
  HALT
a: .word 6
b: .word 5
```

完整指令表、机器字格式、微地址与配置差异见 [ISA 与微程序文档](../docs/ISA_MICROCODE.md)。

## 代码导览

| 文件 | 职责 |
| --- | --- |
| [fpga_cc.py](fpga_cc.py) | C++ 前端的命令行入口，写出汇编和镜像 |
| [fpga_asm.py](fpga_asm.py) | 汇编器的命令行入口 |
| [restricted_cpp.py](fpga_cpu_compiler/restricted_cpp.py) | 词法分析、递归下降解析、抽象语法树与汇编生成 |
| [assembler.py](fpga_cpu_compiler/assembler.py) | 两遍符号解析、16 位编码和镜像文件生成 |
| [../model/reference.py](../model/reference.py) | 独立的顺序 ISA 语义模型 |

维护 C++ 子集时，先更新解析器接受的语法和 `Generator` 的代码生成方式，再在 `tests/host_test_compiler.py` 添加源程序与预期行为。增加 ISA 指令时，需要同步更新汇编器操作码表、参考模型、RTL、文档和测试向量。

## 与 FPGA 下载的边界

本目录不打开串口，也不直接访问 FPGA。宿主机读取 `.bin` 并将其包装为 `BEGIN_LOAD`、`WRITE_BLOCK`、`END_LOAD` 和 `RUN` 帧。FPGA 的 `image_loader` 校验 CRC 后把小端字节对写入主存，CPU 从 manifest 的 `entry_word` 开始取指。帧格式、重试和结果回传由 [host/](../host) 和 [RTL SoC 文档](../rtl/soc/README.md) 定义。
