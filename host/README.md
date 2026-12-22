# 课程核上位机

在工程根目录安装 `host/requirements.txt` 的依赖，然后双击 [启动上位机](启动上位机.cmd)。选择串口后会通过 HELLO 查询调试能力。支持调试时 Watch 自动展开，打开程序后停在第一拍之前。

| 按钮 | 行为 |
| --- | --- |
| 微操作步进 | 走一个微周期，刷新指令、CAR、PC、MAR、MBR、IR、BR、ACC 和 MR |
| 指令步进 | 完成当前一条机器指令，再刷新快照 |
| 运行到结束 | 连续运行并读取最终状态 |
| 停止运行 | 在机器指令边界停止 |

调试时 KEY2 等同微操作步进，SW6 拨上后左四位数码管显示 ACC。Watch 轮询显示板上按键推进后的状态。

```powershell
python compiler/fpga_asm.py examples/multiply.asm --profile course -o build/multiply
python host/fpga_host.py --port COM3 load build/multiply.manifest.json
python host/fpga_host.py --port COM3 debug-run
python host/fpga_host.py --port COM3 step
python host/fpga_host.py --port COM3 instruction-step
python host/fpga_host.py --port COM3 regs
python host/fpga_host.py --port COM3 resume
python host/fpga_host.py --port COM3 result
```

串口默认 115200、8N1。[帧结构与调试字段](../docs/WIRE_V1.md)。
