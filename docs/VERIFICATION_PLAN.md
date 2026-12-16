# 验证指南

[项目首页](../README.md) · [构建指南](../scripts/README.md) · [实板记录](HX7A75C_REGRESSION.md)

验证分三层。Python 参考模型给出指令的预期结果，XSim 检查 RTL 在时钟沿上的动作，板级回归检查下载、运行和引脚连接。按改动涉及的范围选择用例。

## 1. 先验证软件

在仓库根目录运行以下命令。

```powershell
python -m unittest discover -s tests -p "host_test_*.py"
python host/fpga_host.py selftest
```

[编译器测试](../tests/host_test_compiler.py) 覆盖循环、作用域、带符号与无符号比较、短路求值、布尔归一化和宽地址。[协议测试](../tests/host_test_protocol.py) 覆盖帧编解码、校验与客户端请求处理。修改语言语义时，至少保留一个正常输入和一个容易触发错误的边界输入。

## 2. 选择 RTL 仿真

| 套件 | 测试台 | 检查重点 |
| --- | --- | --- |
| `course` | [tb_course.sv](../sim/tb_course.sv) | 求和、补码乘法、逻辑、控制流和非法操作码 |
| `isa_advanced` | [tb_course_isa.sv](../sim/tb_course_isa.sv) | 高级核连接 256 字同步 RAM，验证原始求和机器码、补码乘法和全部基础指令 |
| `advanced` | [tb_advanced.sv](../sim/tb_advanced.sv) | 数据依赖、乱序发射、按序提交、停止与恢复 |
| `differential_course` | [tb_differential.sv](../sim/tb_differential.sv) | 默认 48 个课程核用例 |
| `differential_advanced` | 同一测试台 | 默认 64 个高级核用例 |
| `serial_course`、`serial_advanced` | [tb_serial.sv](../sim/tb_serial.sv) | 串口逐位收发、CRC、重传、按键激励、编译镜像运行与结果回传 |

完整回归可在 PowerShell 中运行。先将 Vivado 路径换成本机安装目录。若使用虚拟环境，可把 `$py` 设为其解释器的绝对路径。

```powershell
$bin = 'G:\AMDDesignTools\2025.2\Vivado\bin'
$py = (Get-Command python).Source
foreach ($suite in 'course','advanced','isa_advanced','differential_course','differential_advanced','serial_course','serial_advanced') {
    ./scripts/run_sim.ps1 -Suite $suite -VivadoBin $bin -Python $py
}
```

每次仿真使用独立目录。成功后查看 `build/sim_<suite>/latest_success.txt` 指向的 `xsim.log`。失败时检查本次新建目录，旧的成功指针可能仍在。按 xvlog、xelab、xsim 的顺序区分语法、展开和运行时错误。

### 差分测试比较什么

[向量生成器](../tests/generate_cpu_vectors.py) 使用默认种子 `0x7020` 生成程序与初始数据，再由 [参考模型](../model/reference.py) 顺序执行。测试台在程序结束时比较 ACC、MR、PC、提交数和指定数据区。出现不一致时，先记下配置、种子和 case 编号，查看本次生成的 `.svh`，再定位到触发差异的机器字。

模型每执行一条指令计一步。RTL 的一条指令可能占用多个时钟，也可能与其他指令重叠。两者的时钟计数无需相等。

### 如何确认控制字实际生效

在 `advanced` 套件里，测试台保持 LOAD 的机器码和内存操作数 `1234` 不变，只在仿真中将 CM 的操作字段临时替换为 NOT，随后阻塞 CBR 三拍。期望值为 `EDCB`，恢复接收后只提交 LOAD 和 HALT 两条指令。测试同时覆盖错误操作码、缺少扩展字和非法 HALT 低字节。

`isa_advanced` 使用讲义第 8 页原始机器码，停机时 `M[A4]=13BA`、`ACC=FFFF`、`PC=000C`。C++ 示例多执行了取回 sum 的操作，返回值在 ACC。两者的结果位置不同。

### 如何判断乱序发射是否工作

对 `LOAD a → MPY b → MPY c → LOAD d → ADD e → HALT`，查看高级核的发射和提交记录。第二条乘法等待前一条乘法的 ACC，后面的 LOAD d 可以先发射。ADD e 必须使用 d 的值。提交时仍按原程序顺序更新架构状态。最终 ACC 正确只能验证运算结果，判断发射顺序还需检查跟踪记录或 ILA 采样。

### 如何复现停止问题

让 CPU 执行无限跳转，在不同取指相位请求 STOP。检查前端的待取指和待译码状态是否清除，ROB 是否能排空，终止后计数器是否稳定。再下载一个会执行 HALT 的程序，确认新运行不受上次停止请求影响。

## 3. 上板验证

按 [HX7A75C 复测流程](HX7A75C_REGRESSION.md) 记录器件、位流摘要、串口号、回归 JSON 和采样 CSV。修改时钟或约束时，还应检查本次实现的时序、DRC 和资源报告。ILA 可观察 FPGA 内部采样到的逻辑值，测量实际引脚电压与边沿需要示波器。

[7020 早期验证记录](PREBOARD.md) 使用另一套器件和约束。跨板迁移时应按实际目标重新构建和测量。
