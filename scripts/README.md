# 课程核工程脚本

| 脚本 | 用途 |
| --- | --- |
| [open_hx7a75c.ps1](open_hx7a75c.ps1) | 打开课程核 Vivado 工程，`-Check` 校验源文件及模块层级 |
| [create_hx7a75c_project.ps1](create_hx7a75c_project.ps1) | 重建课程核 Vivado 工程 |
| [build_hx7a75c.tcl](build_hx7a75c.tcl) | Vivado 批处理综合、布局布线、时序检查和课程位流输出 |
| [run_sim.ps1](run_sim.ps1) | 课程核、完整指令集、差分和串口步进仿真 |
| [run_acceptance_wave.ps1](run_acceptance_wave.ps1) | 生成课程求和的 WDB 和 WCFG |
| [program_hx7a75c.ps1](program_hx7a75c.ps1) | 经 JTAG 加载课程位流，`-CheckOnly` 只验证输入文件 |

在工程根目录可运行 `./scripts/run_sim.ps1 -Suite serial_course`。可选套件还有 `course`、`isa_course` 和 `differential_course`。

运行 `./scripts/run_acceptance_wave.ps1` 后，打开输出目录中的 `acceptance_sum.wdb` 和 `acceptance_sum.wcfg`。波形包含 CAR、控制字、PC、MAR、MBR、IR、BR、ACC 和主存端口。

课程核布线脚本的输出在 Vivado 当前工作目录。用于一键烧写时，将 `fpga_cpu_course_hx7a75c.bit` 放入工程的 `build/hx7a75c_course/`。工程约束使用 `boards/hx7a75c.xdc`。
