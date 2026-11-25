# UART 下载、运行及板级交互 v0.1

所有字段为待实施的协议设计。用户“案件后”按“按键后”理解：下载完成不自动运行，必须按启动键。软件RUN命令仅作为可关闭的开发便利功能。

## 1. 运行控制

```text
RESET → IDLE → LOADING → VERIFYING → ARMED → RUNNING → DONE
                       ↘ ERROR                 ↘ FAULT / STOPPED
```

- `LOADING`期间CPU保持复位/停机；指令、数据和微架构队列不能运行。
- `VERIFYING`检查段范围、profile、版本、长度及全镜像CRC，再从实际RAM回读重算CRC；不能只验证串口收到的字节。
- `ARMED`表示镜像完整且入口有效；按键事件原子启动一次，分配run_id，清空ROB/IQ、失效旧响应，加载入口PC。
- `RUNNING`拒绝所有写RAM/重装镜像命令，允许STATUS、结果事件接收和STOP。停机前不允许host读造成不一致的live内存快照。
- `DONE`锁存已提交结果；`FAULT`记录故障指令PC/原因，不能显示成正常完成。
- 重复按键、键保持或抖动不能重复运行。DONE再次启动默认禁用，必须重新ARM；重新执行需要恢复镜像初始数据，避免上次变量残留。
- RESET可从任意状态中止，镜像valid清零。只复位CPU与完整重新装载不同；不能把已修改数据错误地标为原始已验证镜像。

核外RAM端口A供取指，端口B由LSU与loader按状态仲裁；loader在CPU运行时绝不驱动写使能。结果快照通过独立寄存器给UART/显示，不偷读未提交PRF。

## 2. 字节与帧编码

8N1，无硬件流控；默认115200 baud，实际时钟确定后给出分频误差。UART RX两级同步，使用采样与起止位校验，帧错误丢弃。host至FPGA采用停等协议，一帧得到ACK后才发下一帧，避免无界FIFO。

使用COBS编码整帧，以`00`分隔，接收器设最大编码长度和帧间超时以重新同步。未编码体为：

| 字段 | 字节数 | 定义 |
|---|---:|---|
| version | 1 | 协议版本，初始1 |
| type | 1 | 命令/响应类型 |
| session_id | 4 | 每次装载协商的会话编号 |
| seq | 2 | 会话内请求编号 |
| payload_len | 2 | 最大256字节 |
| payload | 0～256 | 按type定义 |
| crc32 | 4 | 覆盖以上全部未编码头和payload |

多字节整数little-endian。CRC采用CRC-32/ISO-HDLC：poly正常形式0x04C11DB7（反射实现0xEDB88320），init/xorout均FFFFFFFF，refin/refout=true，ASCII `123456789`检查值CBF43926。帧CRC和全镜像CRC目的不同，均保留；CRC不是认证机制。

最大未编码270字节，最大COBS编码272字节，另一个分隔字节。RX至少预留完整最大帧缓冲和处理余量。第一版吞吐不追求乱序分包。

## 3. 命令

| type建议值 | 名称 | 作用 |
|---|---|---|
| 01 | HELLO | 返回版本、profile、主存容量、功能位 |
| 02 | BEGIN_LOAD | 入口、长度、段表、镜像CRC，失效旧镜像 |
| 03 | WRITE_BLOCK | `offset_bytes:u32 + data`；最多252数据字节 |
| 04 | END_LOAD | 检查覆盖完整性并从RAM回读验证，成功ARMED |
| 05 | STATUS | 返回loader/CPU状态、run_id |
| 06 | READ_BLOCK | 仅停机可用，回读内存 |
| 07 | RUN | 开发模式可选；正常展示用实体按键 |
| 08 | STOP | 停止派发，排空后返回STOPPED状态，不等同HALT成功 |
| 09 | RESET | 中止，清空镜像valid及在途状态 |
| 0A | RESULT | 查询最近结果，按run_id去重 |
| 80/81/82 | ACK/NACK/EVENT | 带原seq/type及错误码/运行编号 |

BEGIN_LOAD和WRITE_BLOCK的精确段表二进制schema在M0与manifest同步冻结，固定字段长度与边界均需测试。RAM写入按字对齐，offset/data长度必须为偶数。使用从0开始连续offset，不接受空洞/重叠/乱序块；包含全部初始化数据及必要padding。

host超时建议1秒、最多3次重试，是初始可配置值。FPGA对同session+seq+相同内容的重发返回缓存ACK，不重复副作用；同seq不同内容必须NACK。seq在单会话禁止回绕，达到上限重新HELLO/BEGIN_LOAD。重新连接后的旧包不能混入新会话。

无效CRC/超长帧/非法状态不得写RAM。即使部分块写入，镜像valid仍为0，按键不能启动。运行事件可异步插在完整响应帧之间，TX仲裁必须以完整帧为单位；host用type/session/run_id区分ACK和运行事件。EVENT丢失时可RESULT查询，不能只依赖单次串口输出。

## 4. 结果与显示

结果快照至少包含：profile/isa_version、session_id、run_id、DONE/FAULT/STOPPED、fault_code、fault_pc、last_retired_pc、next_pc、ACC、MR、周期数、退休指令数和可选结果内存段。时间计数器建议64位，区分停机时刻与最后退休时刻。

UART结果是必需验收路径；板载显示是按板资源选择的适配层：

- LED显示ARMED/RUNNING/DONE/FAULT，不能仅凭一个LED表示运算数值正确。
- 数码管可分页显示ACC/MR十六进制或有符号十进制；显示内容来自已提交快照。
- 若板卡没有数码管，采用UART+状态LED完成本期需求；外接显示不作为默认硬件假设。

实体按键在系统时钟域同步后消抖（初始目标20ms），产生一个时钟周期启动事件；用户按住不重复触发。按键/LED极性、系统时钟和PL串口引脚待原理图确定，不写虚构XDC。按键只产生enable，禁止将机械按键直接作为CPU时钟。
