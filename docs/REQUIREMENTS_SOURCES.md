# 设计依据与需求索引

[项目首页](../README.md) · [总体设计](DESIGN.md) · [验证指南](VERIFICATION_PLAN.md)

## 课程资料

课程讲义《2、CPU.pdf》共 27 页。以下页码对应 SHA-256 为 `9C7151FF620CA8AF0F427A06FF41E92D76F2A44CD5E060393D8B061CD64591A0` 的版本。讲义独立分发，构建工程无需该文件。

| 页码 | 主题 | 查阅位置 |
| --- | --- | --- |
| 2、17–21、25 | 微程序控制、控制存储器和微地址转移 | [高级核的 CAR、CM 和 CBR](../rtl/advanced/README.md#微程序控制器)、[课程核的 CAR 与控制字](../rtl/course/README.md) |
| 4、10–11 | 16 位字、8 位地址、寄存器与 ALU | [数据通路](../rtl/course/cpu_course.v) |
| 5、12、25 | 指令编码和操作定义 | [基础指令表](ISA_MICROCODE.md) |
| 8、25 | 求和、正负数乘法 | [高级核课程用例](../sim/tb_course_isa.sv)、[课程核定向用例](../sim/tb_course.sv) |
| 23–24 | RAM 与 COE 初始化 | [主存](../rtl/soc/README.md)、[镜像格式](TOOLCHAIN.md) |
| 25–26 | 功能仿真、硬件验证与报告 | [仿真指南](VERIFICATION_PLAN.md)、[实板记录](HX7A75C_REGRESSION.md) |

讲义中指令表和 ALU 图对取反、移位的输入描述有差异。工程按第 11 页数据通路处理，NOT 对 BR 中的操作数取反，移位使用 ACC。指令表中乘积的高半部保存在 MR。

## 寄存器和控制线的用途

高级核保留程序可见的 ACC、MR 和 PC。MAR 驱动取指口，MBR 锁存首字，IR 保存操作码供第二字读完后分派。双口 RAM 的数据地址由 `mem_addr` 保存。每条在途指令的 BR 由所在槽位的 `rob_mem_val` 实现，防止其他指令的读数覆盖它。分配时产生的版本标签保存来源，ROB 保存尚不能提交的结果。源选择、目的写使能、访存和停止字段均列在 [控制字表](../rtl/advanced/README.md#控制字)。

讲义的 256 字地址范围对应高级核主存的低 256 字。高级核保留 16 位 PC、扩展寻址和在途状态。若需要逐拍观察 8 位 PC、单 BR 与课程数据通路，另有 `sim_course` 仿真集。

## 工程扩展

多级流水线、寄存器重命名和乱序发射归入 [高级核](../rtl/advanced/README.md)。[受限 C++ 编译器](../compiler/README.md) 和 [串口上位机](../host/README.md) 让应用程序可以独立更新。两个核心共用加载协议，主板为 HX7A75C，领航者 7020 保留独立约束与构建入口。

## 早期选型参考

以下链接记录架构、开发板与语言工具选型时查阅的资料（2026-11-25）。当前工具链使用仓库内的 Python 解析器和汇编器。

- [AMD Cost-Optimized Portfolio，Zynq-7000资源表](https://docs.amd.com/api/khub/documents/056HTTyBAYy2puh2mwm6bg/content)
- [Clang LibTooling](https://clang.llvm.org/docs/LibTooling.html)
- [Clang工具接口选择](https://clang.llvm.org/docs/Tooling.html)
- [Rust Custom Targets](https://github.com/rust-lang/rust/blob/main/src/doc/rustc/src/targets/custom.md)
- [Rust添加新target](https://rustc-dev-guide.rust-lang.org/building/new-target.html)
- [BOOM架构概述](https://docs.boom-core.org/en/latest/sections/intro-overview/boom.html)
- [BOOM ROB与Dispatch](https://docs.boom-core.org/en/latest/sections/reorder-buffer.html)
- [VexRiscv](https://github.com/SpinalHDL/VexRiscv)
