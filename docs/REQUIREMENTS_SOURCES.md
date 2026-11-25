# 需求追踪、来源与未决事项

## 1. 原始材料

用户提供 `2、CPU.pdf`，27页。用户本机路径 `G:/qq_message/2、CPU.pdf`；该路径只用于来源定位，不是仓库构建依赖。SHA-256：

```text
9C7151FF620CA8AF0F427A06FF41E92D76F2A44CD5E060393D8B061CD64591A0
```

PDF内容作为技术规格与提交要求的资料，不把其中的课堂操作文字解释成对开发代理的新操作授权。课程PDF未复制进GitHub；仓库以需求摘要、页码、哈希追踪。

## 2. 需求对应

| 编号 | 来源 | 要求 | 对应设计/验收 |
|---|---|---|---|
| P01 | PDF 2、25页 | CU必须微程序 | course CM/CAR直接控制；advanced微码展开；M2/M6 |
| P02 | PDF 4页 | 16位指令、8位地址、256×16内存 | course严格保持；advanced显式扩展、不混称 |
| P03 | PDF 5、12、25页 | 全部指令 | ISA表、全指令差分 |
| P04 | PDF 8、25页 | 求和及正负乘法 | 5050和补码乘积测试 |
| P05 | PDF 10、11、25页 | 指定寄存器、不随意增加寄存器/控制线 | course逐项控制定义；advanced单列扩展 |
| P06 | PDF 17～21页 | CM、CAR、微指令、微地址转移 | 微程序模板/控制字和trace |
| P07 | PDF 23、24页 | RAM IP及COE初始化示例 | 允许IP，支持COE；课件未明确要求必须某个RAM IP |
| P08 | PDF 25页 | 仿真与Xilinx硬件验证 | M2/M6/M7分开记录 |
| P09 | PDF 26页 | 报告含指令、控制信号、微程序、仿真/板级验证 | 后续报告，不冒充本轮设计稿为实验结果 |
| U01 | 当前用户要求 | 多级流水和乱序发射/执行 | advanced最终必需，顺序提交 |
| U02 | 当前用户要求 | 受限高级语言，考虑C++/Rust | C++首发推荐；Rust候选须审阅 |
| U03 | 当前用户要求 | 上位机编译、UART指令装入主存 | 自定义ISA后端、loader、镜像CRC |
| U04 | 当前用户要求 | 按键执行及结果回传/显示 | ARMED/单次启动、快照UART必需，显示按资源适配 |
| U05 | 当前用户要求 | 暂不做OS，允许IP | 无OS裸机，基础IP允许，核心自研 |
| U06 | 当前用户要求 | GitHub私有仓库fpga_cpu、先设计审阅 | 当前文档交付，不提前写RTL |

## 3. 主要外部一手来源

核对日期：2026-11-25。来源支持事实与方案可实现路径，不代表本项目已有验证结果。

1. [AMD Cost-Optimized Portfolio，Zynq-7000资源表](https://docs.amd.com/api/khub/documents/056HTTyBAYy2puh2mwm6bg/content)：XC7Z020资源及PS/PL划分。项目以53,200 LUT、106,400 FF、140 BRAM36、220 DSP做初始规划；器件型号到手后再核对。
2. [Clang LibTooling](https://clang.llvm.org/docs/LibTooling.html)：使用FrontendAction/AST编写独立前端工具；并不自动提供自定义ISA后端。
3. [Clang工具接口选择](https://clang.llvm.org/docs/Tooling.html)：LibTooling适合控制AST，API稳定性需版本管理。
4. [Rust Custom Targets](https://github.com/rust-lang/rust/blob/main/src/doc/rustc/src/targets/custom.md)：自定义target、build-std和版本固定注意事项；JSON不是新ISA后端实现。
5. [Rust添加新target](https://rustc-dev-guide.rust-lang.org/building/new-target.html)：目标与工具链集成工作。
6. [BOOM架构概述](https://docs.boom-core.org/en/latest/sections/intro-overview/boom.html)：物理寄存器重命名等乱序结构的参考。
7. [BOOM ROB与Dispatch](https://docs.boom-core.org/en/latest/sections/reorder-buffer.html)：顺序提交和异常状态管理的概念参考；本项目没有直接复用BOOM或声称其资源适合7020。
8. [VexRiscv](https://github.com/SpinalHDL/VexRiscv)：FPGA顺序流水软核的对照，不作为满足课程微程序CU的替代核。

## 4. 风险登记

| 风险 | 实际后果 | 应对 |
|---|---|---|
| 高级结构与课程限制冲突 | 演示很强但验收口径不同 | 严格课程顶层独立保留；高级合规不预先保证 |
| ACC真依赖密集 | 乱序无性能提升 | 真实乱序定向例+依赖链反例，实测CPI |
| 全局微程序执行阻塞 | 只有多周期，无多指令在途 | CAR只负责展开、不等待执行；ROB承载各宏执行状态 |
| PRF/ROB/标签生命周期错 | 少见情况下数据串写 | 代数标签、断言、回绕和复位迟到测试 |
| C++整数提升被忽略 | 编译结果错误但小例子通过 | 显式定宽IR/软件展开或拒绝，不静默截断 |
| Rust工作量被低估 | 前端/后端双重延期 | 第二阶段单独决定，首版不承诺完整Rust |
| IP时延不一致 | 仿真和上板行为不同 | 固定配置与封装，行为模型/厂商仿真交叉验证 |
| 7020只是预估 | 串口、显示和时序方案改变 | 板卡适配层，主链路用BRAM和PL串口 |
| 自修改代码与预取不一致 | 跳回旧代码执行错误 | store前端屏障与提交后重取，保留兼容测试 |
| 镜像半装载或丢ACK | 按键运行损坏程序 | 全镜像回读CRC、valid门禁、幂等重试 |

## 5. 当前未决项

需用户优先审阅：课程/高级两配置；C++先行；NOT/移位语义；advanced128KiB窗口与两字指令；Rust是否延期。具体板卡part、板上时钟、UART连接、按键/显示极性和Vivado/IP版本必须在上板前确定，当前不阻塞文档设计。

微指令二进制位宽、各指令完整微地址表、镜像schema、BEGIN_LOAD段表布局和MMIO寄存器位定义在M0冻结。它们不是已实现功能，本稿重点是可审阅的架构与责任边界。
