# UART v1 通信协议

[返回项目首页](../README.md) · [板端实现说明](../rtl/soc/uart/README.md) · [加载器 RTL](../rtl/soc/image_loader.sv) · [上位机协议代码](../host/fpga_cpu_host/protocol.py)

本协议定义电脑与 FPGA 之间的程序装载、启动、状态查询和结果读取方式。它服务于单板、单主机、单个活动下载会话。UART 字节流可能丢失、重复或延迟，因此每条命令都带会话号、序号和 CRC，主机能够安全重发。

## 传输约定

- 物理层为 115200 baud、8N1。50 MHz FPGA 时钟下每比特 434 个时钟周期。
- 每帧先经过 COBS 编码，末尾添加 `0x00` 作为唯一帧边界。
- 所有多字节整数为 little-endian。
- `crc32` 使用 CRC-32/ISO-HDLC。初值为 `0xFFFFFFFF`，按常见反射多项式 `0xEDB88320` 累计，最终结果按位取反。
- 未编码的 `payload` 最大为 256 字节。更大的程序由多个 `WRITE_BLOCK` 帧传输。

## 未编码帧布局

COBS 解码后的帧如下。CRC 覆盖从 `version` 到 payload 的全部字节，不覆盖自身。

| 偏移 | 字段 | 类型 | 说明 |
| ---: | --- | --- | --- |
| 0 | `version` | `u8` | 协议版本，v1 固定为 1 |
| 1 | `type` | `u8` | 请求命令或回复类型 |
| 2 | `session` | `u32` | 下载会话编号 |
| 6 | `seq` | `u16` | 会话内请求序号 |
| 8 | `payload_len` | `u16` | payload 字节数，范围 0 至 256 |
| 10 | `payload` | `u8[]` | 命令参数或回复内容 |
| `10+payload_len` | `crc32` | `u32` | 帧 CRC |

回复的 `type` 为 `0x80` 表示 ACK，或 `0x81` 表示 NACK。回复回显请求的 `session` 与 `seq`，其 payload 前两个字节固定为 `request_type:u8, status:u8`。`status=0` 表示成功，其他值为错误。

## 会话、顺序和重传

`HELLO` 是无会话探测命令，`session=0`、`seq=0`。`BEGIN_LOAD` 使用新的非零会话号和 `seq=1`。该会话中随后每个请求的序号必须等于上一次序号加一。

主机发送一个请求后等待回复。如果超时，重发字节完全相同的请求。FPGA 保存最近一次已受理请求的序号、帧 CRC 和回复状态。相同的最近请求只会得到相同回复，不会重复产生 RAM 写入、CPU 启动或状态迁移。相同序号但不同帧内容、会话不匹配和跳号均返回会话错误。

## 请求命令

| 编号 | 命令 | 请求 payload | 成功回复的附加 payload | 允许状态 |
| ---: | --- | --- | --- | --- |
| `0x01` | `HELLO` | 空，会话和序号均为 0 | `profile:u8, capabilities:u8`，课程核返回 0 | 任意 |
| `0x02` | `BEGIN_LOAD` | `entry_word:u16, image_words:u16, image_crc32:u32` | 空 | 未运行 |
| `0x03` | `WRITE_BLOCK` | `offset_bytes:u32, data:2..252 bytes` | 空 | `LOADING` |
| `0x04` | `END_LOAD` | 空 | 空 | `LOADING` |
| `0x05` | `STATUS` | 空 | 运行快照 | 任意 |
| `0x06` | `READ_BLOCK` | `word_address:u16` | `value:u16` | 非 `LOADING`、非 `RUNNING` |
| `0x07` | `RUN` | 空 | 空 | `ARMED` |
| `0x08` | `STOP` | 空 | 空 | `RUNNING` |
| `0x09` | `RESET` | 空 | 空 | 任意 |
| `0x0A` | `RESULT` | 空 | 运行快照 | 任意 |
| `0x0B` | `DEBUG_RUN` | 空 | 空 | `ARMED` |
| `0x0C` | `DEBUG_STEP` | 空 | 微程序快照 | 课程核调试运行中 |
| `0x0D` | `DEBUG_READ` | 空 | 微程序快照 | 课程核调试暂停或 CPU 已停止 |
| `0x0E` | `DEBUG_RESUME` | 空 | 空 | 课程核调试运行中 |
| `0x0F` | `DEBUG_INSTRUCTION` | 空 | 微程序快照 | 课程核调试运行中 |

### HELLO

上位机连接后发送 HELLO。课程核返回 `profile=0`，`capabilities=03H`。位 0 为 Watch 与微操作步进，位 1 为指令步进。

### BEGIN_LOAD、WRITE_BLOCK 和 END_LOAD

`BEGIN_LOAD` 声明入口字地址、完整镜像字数和镜像 CRC。它清除当前写入进度，并复位 CPU。课程核限制 `image_words ≤ 256`，入口必须小于镜像字数。

`WRITE_BLOCK` 的数据必须是偶数字节，`offset_bytes` 必须等于此前已经成功写入的字节数。加载器拒绝空洞、重叠和越过 `image_words*2` 的写入。每两个字节按 `data[0]` 为低字节、`data[1]` 为高字节写入一个 16 位 RAM 字。

`END_LOAD` 仅在全部字节连续写入后有效。加载器依次回读完整镜像，使用相同小端字节顺序计算 CRC。通过时转入 `ARMED`，失败时转入 `ERROR` 并返回校验错误。

### STATUS、RESULT 和 READ_BLOCK

STATUS 与 RESULT 返回相同的运行快照。它们的附加 payload 如下。

| 偏移 | 字段 | 类型 | 含义 |
| ---: | --- | --- | --- |
| 0 | `state` | `u8` | 当前加载器状态 |
| 1 | `run_id` | `u32` | 已接受 RUN 或按键启动的次数 |
| 5 | `acc` | `u16` | CPU ACC 快照 |
| 7 | `mr` | `u16` | CPU MR 快照 |
| 9 | `pc` | `u16` | CPU PC 快照 |
| 11 | `cycles` | `u32` | 本次 CPU 时钟计数 |
| 15 | `retired` | `u32` | 已提交指令数 |

`READ_BLOCK` 在 CPU 未运行且加载器未写镜像时读取一个 16 位字。它适合调试镜像和静态数据，不能用于运行中窥探主存。

### RUN、STOP 和 RESET

RUN 仅接受已通过整镜像 CRC 的 `ARMED` 状态。加载器向 CPU 输出一拍 `cpu_start`，并增加 `run_id`。板上 KEY2 也使用同一启动逻辑。

STOP 仅接受 `RUNNING` 状态。它置位停止请求，CPU 在其定义的安全点完成协作停止，状态随后变为 `STOPPED`。收到 STOP 的 ACK 只说明请求已提交，主机应继续轮询 STATUS 直到不再处于 RUNNING。

RESET 使 CPU 复位并清除停止请求，加载器回到 IDLE。它不会逐字清零 RAM，因此调试时可在 RESET 后通过新的 `BEGIN_LOAD` 覆盖所需镜像。

### 调试命令和快照

`DEBUG_RUN` 启动后暂停在 CAR=`00H`。`DEBUG_STEP` 放行一拍。`DEBUG_INSTRUCTION` 从当前微步骤运行直到 `retired` 增加或 CPU 停机。`DEBUG_READ` 读取快照。`DEBUG_RESUME` 恢复连续执行。重复的步进请求沿用会话重传规则，重发会回包且不会推进 CPU。

附加快照负载为 19 字节，多字节字段采用小端序。

| 偏移 | 字段 | 类型 | 含义 |
| ---: | --- | --- | --- |
| 0 | `state` | u8 | 加载器状态 |
| 1 | `acc` | u16 | 累加器 |
| 3 | `mr` | u16 | 乘积高半字 |
| 5 | `pc` | u16 | 8 位 PC 零扩展 |
| 7 | `car` | u8 | 位 0 至 4 为 CAR |
| 8 | `ir` | u8 | 操作码 |
| 9 | `mar` | u16 | 8 位 MAR 零扩展 |
| 11 | `mbr` | u16 | 机器指令缓冲 |
| 13 | `cm` | u16 | 位 0–5 是 uop，6–10 是 next_target，11–12 是 next_kind |
| 15 | `br` | u16 | 数据操作数 |
| 17 | `flags` | u8 | 位 1/2/3/4 对应 running、done、fault、debug_mode |
| 18 | `cycles_low` | u8 | 运行周期数低 8 位 |

## 状态和错误码

| 值 | 运行状态 | 含义 |
| ---: | --- | --- |
| 0 | `IDLE` | 无已验证镜像 |
| 1 | `LOADING` | 正在接收镜像 |
| 2 | `VERIFYING` | 正在回读 RAM 并计算镜像 CRC |
| 3 | `ARMED` | 镜像有效，等待启动 |
| 4 | `RUNNING` | CPU 正在运行 |
| 5 | `DONE` | CPU 正常结束 |
| 6 | `FAULT` | CPU 报告异常 |
| 7 | `STOPPED` | STOP 后协作停止 |
| 8 | `ERROR` | 镜像或加载错误 |

| 值 | NACK 错误 | 常见原因 |
| ---: | --- | --- |
| 1 | 状态或镜像头错误 | 在错误状态调用命令，入口或镜像长度非法 |
| 2 | 参数或缺块错误 | 写块长度为奇数、偏移不连续、镜像未写完整 |
| 3 | 未知命令 | 命令号未实现 |
| 4 | 会话或序号错误 | session 不匹配、序号跳变或同序号内容不同 |
| 5 | RAM 回读 CRC 不匹配 | 传输数据、RAM 写入或回读与声明 CRC 不一致 |

格式、COBS、帧长度和帧 CRC 错误不会生成 NACK，接收端直接丢弃该帧。主机的超时重传负责恢复通信。

## 实现边界

协议由 [image_loader.sv](../rtl/soc/image_loader.sv) 和 [host/fpga_cpu_host](../host/fpga_cpu_host/) 共同实现。修改该文档中的字段、命令、状态码或字节序时，必须同步修改两端并运行 [协议测试](../tests/host_test_protocol.py) 与串口仿真。新增命令时，应先确定它是否会改变 RAM、CPU 运行状态或外部可见副作用，并使其具备可重传的行为。
