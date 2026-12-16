"""检查 ``capture_hx7a75c.ps1`` 导出的 ILA CSV。

本工具把示波器式采样记录转换为三个可复核结论，UART 位时长、STOP 排空时间
和独立年轻 LOAD 先于较老依赖 MPY 发射的乱序证据。
"""
import argparse
import csv
import json
import re
from pathlib import Path

CLOCK_NS = 20
CORE = "advanced.core/"


def require(condition, message):
    """为 CSV 检查提供简洁一致的断言入口。"""
    if not condition:
        raise AssertionError(message)


def read_capture(directory, name):
    """读取一个固定深度的 Vivado 导出，并确认触发点位置。"""
    with (directory / f"{name}.csv").open(encoding="utf-8-sig", newline="") as handle:
        reader = csv.DictReader(handle)
        next(reader)  # Vivado radix row.
        rows = list(reader)
    require(len(rows) == 8192, f"{name}: unexpected capture size")
    triggers = [i for i, row in enumerate(rows) if row["TRIGGER"] == "1"]
    require(triggers == [512], f"{name}: unexpected trigger position")
    return rows, triggers[0]


def find(rows, start, signal, value):
    """返回某探针从给定样本开始第一次出现目标值的位置。"""
    return next(i for i in range(start, len(rows)) if rows[i][signal] == value)


def uart(directory, name, signal):
    """检查 RX 或 TX 空闲高电平、起始位宽度、首字节和停止位。"""
    rows, trigger = read_capture(directory, name)
    require(all(row[signal] == "1" for row in rows[:trigger]), f"{name}: idle is not high")
    require(rows[trigger][signal] == "0", f"{name}: missing falling start edge")
    bit_ticks = find(rows, trigger, signal, "1") - trigger
    require(abs(bit_ticks - 434) <= 1, f"{name}: unexpected start bit duration")
    data = sum(int(rows[trigger + int((i + 1.5) * bit_ticks)][signal]) << i for i in range(8))
    require(data == 3, f"{name}: unexpected first HELLO/ACK COBS byte")
    require(rows[trigger + int(9.5 * bit_ticks)][signal] == "1", f"{name}: invalid stop bit")
    return {"start_bit_ns": bit_ticks * CLOCK_NS, "first_byte_hex": f"{data:02X}"}


def stop(directory):
    """检查 STOP 从被接收至前端排空和 LED 更新的采样延迟。"""
    rows, trigger = read_capture(directory, "stop")
    require(rows[trigger]["cpu_stop"] == rows[trigger]["running"] == "1", "STOP did not arrive while running")
    done = find(rows, trigger, "done", "1")
    delay = done - trigger
    require(0 < delay <= 64, "STOP did not drain within 64 clocks")
    for row in rows[done:]:
        require(all(row[signal] == "0" for signal in (
            "running", "fault", CORE + "fetch_pending", CORE + "decode_pending",
        )) and row["done"] == "1", "CPU did not remain stopped with an empty front end")
    led = find(rows, trigger, "led_OBUF_1[0:0]", "0")
    require(led == done + 1, "run LED did not turn off after STOP")
    return {"stop_to_done_cycles": delay, "stop_to_done_ns": delay * CLOCK_NS,
            "run_led_off_ns": (led - trigger) * CLOCK_NS}


def reorder(directory):
    """用 ROB 发射探针证明年轻独立 LOAD 可越过较老依赖 MPY。"""
    rows, trigger = read_capture(directory, "reorder")
    def probe(name):
        # 后缀来自 Vivado 展平数组时的自动命名，不能用它识别槽号。
        pattern = re.escape(CORE + name) + r"(?:_\d+)?(?:\[4:0\])?"
        hits = [key for key in rows[0] if re.fullmatch(pattern, key)]
        require(len(hits) == 1, f"Missing or ambiguous probe {name}: {hits}")
        return hits[0]

    young = find(rows, trigger, probe("rob_exec_started[3]"), "1")
    older = find(rows, trigger, probe("rob_exec_started[2]"), "1")
    done = find(rows, trigger, "done", "1")
    require(young < older < done and rows[young][CORE + "mul_busy"] == "1",
            "the younger LOAD did not issue ahead of the dependent MPY")
    require(all(row["fault"] == "0" for row in rows), "fault appeared during reorder capture")
    led = find(rows, trigger, "led_OBUF[1:1]", "1")
    require(led == done + 1, "completion LED did not turn on after HALT")
    result = {"load_issue_from_start_cycles": young - trigger, "older_mpy_issue_from_start_cycles": older - trigger,
              "issue_gap_ns": (older - young) * CLOCK_NS, "start_to_done_cycles": done - trigger}
    # 历史位流不含微程序探针。新位流要求 6 条机器指令的执行行与 CBR 一一对应。
    if any(key.startswith(CORE + "car") for key in rows[0]):
        car, kind = probe("car"), probe("cbr_kind")
        entries, controls = [], []
        for i in range(trigger + 1, done):
            address = int(rows[i][car], 16)
            if 5 <= address <= 0x15:
                entries.append(address)
                require(int(rows[i+1][car], 16) == 1, "Missing allocation microcycle")
                controls.append(int(rows[i+1][kind], 16))
        require(entries == [6,12,12,6,7,11], f"Wrong CAR entries: {entries}")
        require(controls == [2,8,8,2,3,7], f"Wrong CBR operations: {controls}")
        result.update(car_entries=entries, cbr_kinds=controls)
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    directory = parser.parse_args().directory
    checks = {
        "uart_rx": uart(directory, "uart_rx", "uart_rxd_IBUF"),
        "uart_tx": uart(directory, "uart_tx", "uart_txd_OBUF"),
        "stop": stop(directory),
        "reorder": reorder(directory),
    }
    output = json.dumps(checks, indent=2) + "\n"
    (directory / "capture_checks.json").write_text(output, encoding="utf-8")
    print(output, end="")
