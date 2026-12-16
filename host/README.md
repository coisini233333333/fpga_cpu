# 上位机工具

[返回项目首页](../README.md) · [编译器](../compiler/README.md) · [片上系统与串口协议](../rtl/soc/README.md) · [协议线格式](../docs/WIRE_V1.md)

`host/` 是 FPGA CPU 的控制端。它把汇编或受限 C++ 源文件变成主存镜像，经 USB-UART 下载到 FPGA，在程序结束后读回寄存器和运行统计。这里的代码可以运行在普通 Windows、Linux 或 macOS 主机上，板端只需要实现 `rtl/soc/` 定义的 UART 装载器。

## 先运行一个示例

从仓库根目录安装依赖并启动图形界面。

```powershell
python -m pip install -r host/requirements.txt
python host/fpga_gui.py
```

界面会列出当前可用串口。连接 HX7A75C 后，选择其 FTDI 对应的端口，点击“运行累加”。该示例会编译 [sum_1_100.cpp](../examples/sum_1_100.cpp)，写入板上主存，启动 CPU，并检查最后的 `ACC` 是否为 `5050`。实板常用 115200 baud、8N1，端口名称因计算机而异。

也可以直接双击 [启动上位机.cmd](启动上位机.cmd)。脚本等价于从 `host/` 目录启动 `fpga_gui.py`。

## 常用工作流

```text
源程序 (.cpp / .asm)
        │
        ├─ C++ 时由 compiler/ 生成汇编
        ├─ 汇编器生成小端 16 位主存镜像
        ▼
FpgaClient.begin_load / write_image / end_load
        │  COBS 帧 + 每帧 CRC + 整体镜像 CRC
        ▼
FPGA image_loader 写入 BRAM
        │
        ├─ STATUS 确认 ARMED
        ├─ RUN 启动 CPU
        └─ RESULT 读回 ACC、MR、PC、周期数和提交数
```

下载是一个事务。`BEGIN_LOAD` 声明入口地址、镜像字数和镜像 CRC，`WRITE_BLOCK` 以最多 252 个数据字节的块写入，`END_LOAD` 由板端回读主存并核验整体 CRC。只有该核验成功，板端才进入 `ARMED` 并接受 `RUN`。这一点使得串口中断或字节错误不会把半个程序作为可执行镜像启动。

图形界面把耗时任务放在后台线程。Tkinter 主线程只处理控件、日志和结果展示，后台线程负责编译、串口收发和轮询，因此下载或运行时窗口仍保持响应。停止按钮先请求 `STOP`，板端在安全边界停机。30 秒运行上限和停止确认失败后的 `RESET` 用于恢复可继续装载的状态。

## 命令行工具

[fpga_host.py](fpga_host.py) 使用与界面相同的客户端库，适合脚本和故障定位。`load` 把会话标识与下一请求序号保存到 `.fpga_cpu_sessions.json`，因此之后的 `run`、`status`、`result` 可以在独立命令中延续同一串口会话。

```powershell
# 本地协议自检，不需要板卡
python host/fpga_host.py selftest

# 先由 compiler/fpga_cc.py 或其他流程生成 manifest 和 bin
python host/fpga_host.py --port COM3 load build/demo/sum.manifest.json
python host/fpga_host.py --port COM3 run
python host/fpga_host.py --port COM3 status
python host/fpga_host.py --port COM3 result

# 读取主存一个 16 位字，地址支持 0x 前缀
python host/fpga_host.py --port COM3 read-word 0x0066
```

清单中的 `profile` 必须匹配已下载的 FPGA 位流。`course` 对应课程 CPU，`advanced` 对应带寄存器重命名、重排序缓冲和动态发射的 CPU。命令行在装载前也会校验清单记录的镜像 CRC。

## 目录与维护入口

| 路径 | 职责 | 修改时需要同步关注 |
| --- | --- | --- |
| [fpga_gui.py](fpga_gui.py) | Tkinter 图形上传器、示例和运行状态展示 | 示例程序、状态码和后台线程事件 |
| [fpga_host.py](fpga_host.py) | 可脚本化的命令行入口 | 会话文件格式、清单字段 |
| [fpga_cpu_host/client.py](fpga_cpu_host/client.py) | 停等式事务客户端和主存镜像下载 | 重试规则、状态包结构、板端命令语义 |
| [fpga_cpu_host/protocol.py](fpga_cpu_host/protocol.py) | COBS、帧头、CRC 和帧切分 | [WIRE_V1.md](../docs/WIRE_V1.md)、RTL 解帧状态机 |
| [requirements.txt](requirements.txt) | 物理串口依赖 | 开发机 Python 环境 |

修改协议时需核对 `client.py` 的状态包，在 [protocol.py](fpga_cpu_host/protocol.py) 和 `rtl/soc/image_loader.sv` 中成对修改。若命令、字段长度或 CRC 定义变化，请同时更新 [WIRE_V1.md](../docs/WIRE_V1.md)、单元测试和两端实现。

## 编程接口

`FpgaClient` 接收一个有 `read`、`write` 方法的传输对象，因此单元测试可传入内存假串口，实机由 `open_serial()` 返回 PySerial 串口。下面的脚本使用首页生成的高级核求和镜像，从仓库根目录运行。

```python
from pathlib import Path
import sys
import time

sys.path.insert(0, "host")
from fpga_cpu_host.client import FpgaClient, open_serial

image_bytes = Path("build/demo/sum.bin").read_bytes()

with open_serial("COM3") as port:
    cpu = FpgaClient(port)
    if cpu.hello() != 1:
        raise RuntimeError("该示例需要高级核位流")
    cpu.load(entry_word=0, image=image_bytes)
    cpu.run()
    deadline = time.monotonic() + 10
    while cpu.status().state == 4:
        if time.monotonic() >= deadline:
            cpu.stop()
            raise TimeoutError("已请求停止，请继续查询状态")
        time.sleep(0.05)
    result = cpu.result()
    if result.state != 5:
        raise RuntimeError(f"运行异常，状态为 {result.state}")
    print(result.acc)
```

`CpuStatus` 的字段依次是板端状态、运行编号、`ACC`、`MR`、`PC`、时钟周期和已提交指令数。数值采用无符号传输，界面按照显示需要同时给出十进制和十六进制。

## 排查顺序

1. 使用 `python host/fpga_host.py selftest` 检查本地帧编解码。
2. 在界面点击“刷新”，确认出现 FTDI 串口。没有出现时先检查 USB 线、板卡供电和驱动。
3. 使用 `HELLO` 完成的界面日志确认板端 profile。profile 不匹配说明当前位流与准备的镜像来自不同 CPU 配置。
4. 下载后若没有“主存回读校验通过”，检查串口连线、波特率及 `image_loader` 的帧错误指示。
5. `RESULT` 中 `state` 非正常停机时，对照 [片上系统说明](../rtl/soc/README.md) 与 CPU 对应 README 查看状态码和寄存器值。
