# 从串口下载到读取结果

[项目首页](../README.md) · [上位机操作](../host/README.md) · [加载器 RTL](../rtl/soc/uart/README.md) · [帧字段与错误码](WIRE_V1.md)

一次下载建立一个会话。一条命令发送后，客户端等待与该请求匹配的响应，再发送下一条。串口参数为 115200、8 位数据、无校验、1 位停止位。

## 一次正常运行

```mermaid
sequenceDiagram
    participant H as 上位机
    participant L as 加载器
    participant M as 主存
    participant C as CPU
    H->>L: HELLO
    L-->>H: course 或 advanced
    H->>L: BEGIN_LOAD（入口、字数、CRC）
    L->>C: 复位
    loop 按字节偏移递增
        H->>L: WRITE_BLOCK
        L->>M: 每两字节写一个字
        L-->>H: ACK
    end
    H->>L: END_LOAD
    M-->>L: 顺序回读镜像
    L-->>H: 校验通过，已就绪
    H->>L: RUN（也可按 KEY2）
    L->>C: 从入口开始取指
    loop 等待终态
        H->>L: STATUS
        L-->>H: 当前状态和计数
    end
    C-->>L: 结束
    H->>L: RESULT
    L-->>H: 状态、运行编号、ACC、MR、PC、时钟与提交数
```

图中省略了部分命令应答。RUN 的 ACK 表示启动请求已被接受。即使程序很短，也应根据返回状态判断它是否正常结束。

## 状态、指示灯与下一步

LED 按逻辑值 `led[1:0]` 排列。几个状态共用同一组灯，精确状态从串口读取。

| 编号 | 状态 | LED | 含义与操作 |
| --- | --- | --- | --- |
| 0 | IDLE | 00 | 等待下载 |
| 1 | LOADING | 00 | 按连续偏移写入镜像 |
| 2 | VERIFYING | 00 | 等待回读 CRC 结束 |
| 3 | ARMED | 01 | 可以按 KEY2 或发送 RUN |
| 4 | RUNNING | 01 | 轮询状态，必要时发送 STOP |
| 5 | DONE | 10 | 正常结束，读取结果 |
| 6 | FAULT | 11 | 检查 PC 附近的指令编码与访问地址 |
| 7 | STOPPED | 00 | 已主动停止，可以重新装载 |
| 8 | ERROR | 11 | 镜像校验失败，重新下载 |

RUN 只在 ARMED 时有效。程序运行中可能改写数据区，再次运行同一示例时重新下载即可恢复初始数据。STOP 允许高级核排空已经分配的指令。RESET 使控制器回到 IDLE。停止后检查状态，避免把中途的 ACC 当成正常返回值。

## 三个常见问题

- **下载较大程序时出现偏移错误**。检查 WRITE_BLOCK 的偏移是否按字节累计。每块最多 252 字节数据，另有 4 字节偏移。入口地址和 READ_BLOCK 地址按字计算。
- **另开一个终端后命令被拒绝**。命令行工具按串口保存会话编号和下一个序号。关闭同时使用该端口的其他客户端。板卡重新配置后，重新执行 load 建立会话。
- **收不到有效帧**。先确认串口号、波特率和位流，检查接收帧末尾的零分隔符。帧校验错误会导致请求被丢弃。整幅镜像校验出错则发生在 END_LOAD 的回读阶段。

维护客户端时从 [FpgaClient](../host/fpga_cpu_host/client.py) 的 `load` 和 `_request` 入手。板端对应 [image_loader.sv](../rtl/soc/image_loader.sv) 的 `HANDLE`、`WRITE`、`READ_CRC` 和 `REPLY`。
