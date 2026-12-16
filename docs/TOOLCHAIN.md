# 工具链与程序镜像

[项目首页](../README.md) · [编译器用法](../compiler/README.md) · [指令编码](ISA_MICROCODE.md) · [串口下载](SERIAL_BOARD.md)

## 开发环境

| 要做的事 | 工具 |
| --- | --- |
| 编译、汇编、运行参考模型 | Python 3.10+，只用标准库 |
| 使用 USB-UART | Python 和 [pyserial](../host/requirements.txt) |
| 运行图形界面 | 再加 Tkinter，可用 `python -m tkinter` 检查 |
| RTL 仿真、构建与 JTAG 调试 | Windows PowerShell、Vivado 2025.2，安装时选择 Artix-7 器件支持和线缆驱动。7020 构建另需 Zynq-7000 支持 |

从项目根目录创建独立环境。下列命令直接调用环境中的解释器，适用于没有启用 PowerShell 激活脚本的机器。

```powershell
python -m venv .venv
$py = ".\.venv\Scripts\python.exe"
& $py -m pip install -r host/requirements.txt
New-Item -ItemType Directory -Force build/demo | Out-Null
& $py compiler/fpga_cc.py examples/sum_1_100.cpp --profile advanced -o build/demo/sum
& $py model/fpga_sim.py build/demo/sum.manifest.json
```

Vivado 的路径参数与脚本入口见 [构建指南](../scripts/README.md)。Windows 上若 XSim 的子进程无法处理路径，可在短英文目录下运行源码副本。复制源码即可，无需复制旧的 build 或虚拟环境。

## 源程序约定

程序只有一个无参数入口 `fpga_main()`，返回类型可为 `int16_t`、`uint16_t` 或 `bool`。局部变量在编译时分配内存地址，表达式当前值放在 ACC 中。返回语句把返回值留在 ACC，再执行 HALT。布尔值统一为 0 或 1。

[解析器与代码生成器](../compiler/fpga_cpu_compiler/restricted_cpp.py) 直接处理这一语法子集。循环生成标签与跳转，短路表达式生成条件分支，定宽算术保留低 16 位。若两个有符号数异号，直接用减法结果的符号判断大小可能溢出。生成器先检查两侧符号，再对同号值作差。这也是简单的循环条件会生成多条指令的原因。

手写汇编可跳过语言前端。下面的乘法例应得到 ACC = 30、MR = 0。

```powershell
& $py compiler/fpga_asm.py examples/multiply.asm --profile advanced -o build/demo/multiply
& $py model/fpga_sim.py build/demo/multiply.manifest.json
```

## 镜像文件之间的关系

[汇编器](../compiler/fpga_cpu_compiler/assembler.py) 先计算标签的字地址，再编码每条指令。输出从字地址零开始，直到最后一个已分配字。`.org` 跳过的空间按零填充。二进制文件中每个字低字节在前。文本形式的 `.mem` 和 `.coe` 则按完整机器字书写。

| 清单字段 | 含义 | 维护时要注意 |
| --- | --- | --- |
| `profile` | 目标配置 | CLI 会和 HELLO 返回值核对 |
| `binary` | 二进制文件名 | 相对于清单所在目录解析 |
| `entry_word` | 启动时加载到 PC 的地址 | 单位为字 |
| `segments` | 当前为一段连续镜像 | 字数乘二等于字节数 |
| `total_payload_bytes` | 原始二进制长度 | 不计串口帧头、CRC 和分隔符 |
| `payload_crc32` | 整个二进制的 CRC | 可用 Python 的 `zlib.crc32` 重算 |
| `symbols` | 标签到字地址的映射 | 用于定位变量和分支 |
| `source_sha256` | 汇编器输入文本的 SHA-256 | C++ 路径中对应生成的汇编文本 |

上位机解析清单后把入口、字数和 CRC 放进 BEGIN_LOAD，再把二进制内容分块发送。板端无需解析 JSON。示例中的变量地址可用 `symbols` 查找，停机后再用 [read-word](../host/README.md) 检查内存。

## 如何定位编译错误

先查看生成的汇编。标签和跳转不符合预期时，检查语法树与代码生成。汇编正确但机器字错误时，核对两遍汇编的地址步长。模型结果正确而板端结果异常时，先检查镜像 CRC、目标配置和入口，再用 [差分仿真](VERIFICATION_PLAN.md) 缩小范围。
