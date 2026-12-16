# UART、镜像装载与运行控制

[返回板级系统](../README.md) · [帧格式定义](../../../docs/WIRE_V1.md) · [物理层 RTL](../uart_phy.sv) · [加载器 RTL](../image_loader.sv) · [上位机实现](../../../host/README.md)

电脑端工具不直接访问 FPGA RAM。它把程序镜像包装成可校验、可重传的 UART 帧。板端加载器验证每一帧，连续写入 RAM，完成整镜像回读 CRC 后才允许 CPU 执行。串口传输错误、重复发送和不完整镜像由此被隔离在 CPU 执行之外。

## 一次完整通信

```mermaid
sequenceDiagram
    participant H as 上位机
    participant U as UART/加载器
    participant M as BRAM
    participant C as CPU
    H->>U: HELLO
    U-->>H: profile
    H->>U: BEGIN_LOAD(entry, words, image CRC)
    U-->>H: ACK
    loop 每块最多 252 字节
        H->>U: WRITE_BLOCK(offset, bytes)
        U->>M: 写入 16 位字
        U-->>H: ACK
    end
    H->>U: END_LOAD
    U->>M: 逐字回读并计算 CRC
    U-->>H: ACK，状态为 ARMED
    H->>U: RUN
    U->>C: 一个 clk 的 cpu_start
    U-->>H: ACK
    loop 查询进度
        H->>U: STATUS
        U-->>H: 状态与寄存器快照
    end
    C-->>U: done/fault 与寄存器快照
    H->>U: RESULT
    U-->>H: ACC、MR、PC、cycles、retired
```

## 物理层

`uart_phy.sv` 实现 115200 baud、8 数据位、无校验、1 停止位。50 MHz 时钟下一个比特为 434 个时钟周期。接收端将异步 `rx` 两级同步，起始位半位后确认有效，再在各数据位中心采样。收到有效停止位时输出一拍 `rx_valid` 与 `received` 字节。

发送端使用 `tx_valid` / `tx_ready` 握手。`tx_ready=1` 表示发送器空闲，上层可在该拍提交一个字节。发送顺序为起始位、最低有效位到最高有效位、停止位。COBS 将有效载荷中的零字节移除，串口可用单个 `0x00` 可靠标记一帧结束。

## 帧格式

完整定义见 [WIRE_V1.md](../../../docs/WIRE_V1.md)。未编码帧采用 little-endian 字段。

| 偏移 | 字段 | 大小 | 作用 |
| ---: | --- | ---: | --- |
| 0 | `version` | 1 | 固定为 1 |
| 1 | `type` | 1 | 请求命令或回复类型 |
| 2 | `session` | 4 | 一次镜像下载的会话编号 |
| 6 | `seq` | 2 | 会话内严格递增的请求序号 |
| 8 | `payload_len` | 2 | 负载字节数，最大 256 |
| 10 | `payload` | 可变 | 命令参数或回复内容 |
| 末尾 | `crc32` | 4 | 覆盖此前未编码字节的 CRC-32/ISO-HDLC |

整帧在发送前进行 COBS 编码，并在末尾添加 `0x00`。接收端依次检查 COBS、版本、长度与 CRC。格式、超时、COBS 或帧 CRC 错误会被静默丢弃，因为没有可靠的会话和序号可以生成回复。

## 会话与重传

上位机每次发一个请求并等待回复。超时后，应使用完全相同的 session、seq 和内容重发。加载器保存最近受理请求的 `seq`、帧 CRC 与回复状态。收到相同请求时只重发结果，不会再次写 RAM、启动 CPU 或改变运行编号。

`BEGIN_LOAD` 开启新会话，它要求非零 session 和 `seq=1`。后续请求的序号严格加一，加载器因而能够拒绝串台、乱序和被错误拼接的请求。

## 镜像装载

镜像是连续的 16 位字数组。程序入口、字数与整镜像 CRC 由 `BEGIN_LOAD` 声明。

1. `BEGIN_LOAD` 检查 profile 的最大镜像字数，清零写入计数，并复位 CPU。
2. `WRITE_BLOCK` 负载从 `offset_bytes:u32` 开始，后接 2 至 252 个偶数字节。偏移必须恰等于当前累计写入量，两个小端字节组合为一个 RAM 字。
3. `END_LOAD` 只有在镜像完整连续时才有效。加载器从 `0` 到 `limit-1` 回读 RAM，按相同字节顺序重新计算 CRC。
4. CRC 匹配后转入 `ARMED`。不匹配时转入 `ERROR`，CPU 无法启动。

高级配置镜像上限为 `0xFFF0` 个字，课程配置为 256 个字。镜像长度必须包括程序、静态数据及其间空洞。

## 运行和结果

| 命令 | 允许状态 | 动作 | 结果 |
| --- | --- | --- | --- |
| `RUN` | `ARMED` | 输出一拍 `cpu_start`，递增 `run_id` | `RUNNING` |
| `STOP` | `RUNNING` | 置位 `cpu_stop`，等待核心协作排空 | `STOPPED` |
| `RESET` | 任意 | 输出 `cpu_reset`，清除停止请求 | `IDLE` |
| `STATUS` | 任意 | 获取当前快照 | 状态和寄存器 |
| `RESULT` | 任意 | 使用相同快照格式 | 状态和寄存器 |
| `READ_BLOCK` | 非装载、非运行 | 读取一个 RAM 字 | `value:u16` |

`DONE` 表示 CPU 执行 `HALT` 正常结束，`FAULT` 表示 CPU 报告异常。`RESULT` 返回 CPU 直接输出的 ACC、MR、PC、`cycles` 与 `retired`，高级核中这些值也只反映按程序顺序提交的架构状态。

## 协同修改与验证

修改帧字段、命令号、状态码、CRC 或 COBS 行为时，需要同步更新 [协议契约](../../../docs/WIRE_V1.md)、[加载器 RTL](../image_loader.sv)、[上位机实现](../../../host/fpga_cpu_host/) 和协议测试。改动后先运行协议单元测试与 `sim/tb_serial.sv`。变动波特率、时钟或板卡引脚后，还应在目标板验证 `HELLO`、完整装载、CRC 拒绝、RESULT、STOP 与重复帧。
