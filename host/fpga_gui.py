"""FPGA CPU 的桌面上传器。

Tkinter 只能由创建窗口的主线程访问。编译、串口下载和状态轮询在工作线程中
完成，再通过 ``events`` 队列把日志和结果交还给界面线程。
"""
from __future__ import annotations

from pathlib import Path
from queue import Empty, Queue
from threading import Event, Thread
import sys
import time
import tkinter as tk
from tkinter import filedialog, ttk

from serial.tools import list_ports

from fpga_cpu_host.client import CpuStatus, FpgaClient, HostError, open_serial
from watch_decode import instruction_view, micro_view

# 所有内置示例和编译器路径都从仓库根目录解析，启动目录不会影响运行。
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "compiler"))
from fpga_cpu_compiler.assembler import assemble_text
from fpga_cpu_compiler.restricted_cpp import compile_cpp

# 每项依次为界面标题、用途、仓库内文件名和成功时的 ACC 预期值。
EXAMPLES = (
    ("累加", "1 + 2 + … + 100", "sum_1_100.cpp", 5050),
    ("乘法", "6 × 5", "multiply.asm", 30),
    ("条件跳转", "判断 12 ≥ 7", "branch.asm", 1),
)
# 这些状态值来自 image_loader.sv。界面只需区分可启动、运行中和结束态。
PROFILES = {0: "course"}
ARMED, RUNNING, DONE = 3, 4, 5
TERMINAL_STATES = {DONE: "正常停机", 6: "CPU 异常", 7: "已停止", 8: "板端错误"}
RUN_TIMEOUT_S = 30
WATCH_FIELDS = (
    ("car", "CAR", 2), ("ir", "IR", 2), ("mar", "MAR", 2), ("mbr", "MBR", 4),
    ("br", "BR", 4), ("uop", "微操作编号", 2), ("next_kind", "后继方式", 0),
    ("next_target", "控制字目标", 2), ("acc", "ACC", 4), ("mr", "MR", 4),
    ("pc", "PC", 2), ("cycles_low", "周期低字节", 2),
)


def probe_board(port, events):
    """只查询 HELLO，不改动板端程序和会话。"""
    try:
        with open_serial(port) as serial_port:
            client = FpgaClient(serial_port, timeout_s=0.4, retries=2)
            profile = client.hello()
            events.put(("capability", profile == 0 and client.debug_capable and client.instruction_step_capable))
    except (OSError, RuntimeError, ValueError) as error:
        events.put(("log", f"未能识别 {port} · {error}"))
    finally:
        events.put(("probe_finished", None))


def debug_loop(client, events, stop, commands):
    """保持同一会话，串行处理 GUI 命令和板上按键后的快照。"""
    snapshot = client.debug_snapshot()
    # 第一个快照中的 CAR 是尚未执行的当前 CM 行，故没有“刚执行”行。
    events.put(("watch", (snapshot, None)))
    events.put(("debug_paused", None))
    while snapshot["running"] and not stop.is_set():
        try:
            command = commands.get(timeout=0.2)
        except Empty:
            command = None
        if stop.is_set():
            break
        if command == "resume":
            if client.status().state == RUNNING:
                try:
                    client.debug_resume()
                except HostError:
                    if client.status().state not in TERMINAL_STATES:
                        raise
            break
        if command in ("step", "instruction"):
            # 板上按键也可能刚好完成最后一拍。
            before = client.debug_snapshot()
            executed_car = before["car"] if before["running"] else None
            try:
                snapshot = client.debug_snapshot(step=command == "step", instruction=command == "instruction") if before["running"] else before
            except HostError:
                if client.status().state not in TERMINAL_STATES:
                    raise
                snapshot = client.debug_snapshot()
                executed_car = None
        else:
            snapshot = client.debug_snapshot()
        # GUI 单步比较前后快照，板上按键轮询则显示最新的 CAR。
        events.put(("watch", (snapshot, executed_car if command in ("step", "instruction") else None)))
        if command in ("step", "instruction") and snapshot["running"]:
            events.put(("debug_paused", None))
    return snapshot



def run_program(port: str, source: Path, expected: int | None, events: Queue, stop: Event, commands: Queue):
    """工作线程入口，完成编译、装载、运行、停止和结果读取。

    线程不直接调用任何 Tkinter 控件。它向 ``events`` 写入 ``log``、``running``、
    ``result`` 等事件，``Uploader.drain_events`` 再在 GUI 线程内更新窗口。
    """
    def log(message):
        events.put(("log", message))

    try:
        if source.suffix.lower() not in {".asm", ".s", ".cpp"}:
            raise ValueError("请选择 .asm、.s 或 .cpp 文件。")
        # utf-8-sig 同时兼容普通 UTF-8 和 Windows 常见的 BOM 文件。
        text = source.read_text(encoding="utf-8-sig")
        with open_serial(port) as serial_port:
            client = FpgaClient(serial_port)
            profile = PROFILES.get(client.hello())
            if profile is None:
                raise HostError("请烧录课程核位流。当前板端的 CPU 配置不受支持。")
            debug = client.debug_capable and client.instruction_step_capable
            events.put(("capability", debug))
            log(f"已连接 {port} · {profile} · 115200 baud")
            if source.suffix.lower() == ".cpp":
                # C++ 在主机端降为当前板端 profile 支持的汇编，再统一汇编成镜像。
                text = compile_cpp(text, profile).assembly
            image = assemble_text(text, profile)
            binary = image.binary()
            log(f"正在下载 {len(binary):,} 字节，入口 0x{image.entry_word:04X}")
            client.load(image.entry_word, binary)
            log("主存回读校验通过")
            status = client.status()
            if status.state == ARMED:
                if stop.is_set():
                    return
                if debug:
                    client.debug_run()
                    debug_loop(client, events, stop, commands)
                else:
                    log("正在启动 CPU")
                    client.run()
            elif status.state != RUNNING and status.state not in TERMINAL_STATES:
                raise HostError(f"校验后 CPU 状态异常（{status.state}）。")
            events.put(("running", None))
            deadline = time.monotonic() + RUN_TIMEOUT_S
            stop_requested = False
            while True:
                # STATUS 是轮询命令，RESULT 在结束后读取相同格式的最终快照。
                status = client.status()
                if status.state in TERMINAL_STATES:
                    break
                if status.state != RUNNING:
                    raise HostError(f"运行时 CPU 状态异常（{status.state}）。")
                if stop_requested and time.monotonic() >= deadline:
                    log("板端未确认停止，正在复位 CPU")
                    client.reset()
                    result = client.result()
                    if result.state != 0:
                        raise HostError(f"复位后 CPU 状态异常（{result.state}）。")
                    events.put(("reset", None))
                    return
                if not stop_requested and (stop.is_set() or time.monotonic() >= deadline):
                    log("正在停止 CPU" if stop.is_set() else "运行超时，正在停止 CPU")
                    try:
                        client.stop()
                    except HostError:
                        # A program can halt between the STATUS and STOP requests.
                        if client.status().state not in TERMINAL_STATES:
                            raise
                    stop_requested = True
                    deadline = time.monotonic() + 3
                time.sleep(0.05)
            result = client.result()
            if debug:
                events.put(("watch", (client.debug_snapshot(), None)))
            events.put(("result", (result, expected)))
    except (OSError, RuntimeError, ValueError) as error:
        events.put(("error", str(error)))
    finally:
        events.put(("finished", None))


class Uploader:
    """主线程的窗口、控件状态和工作线程事件消费者。"""
    def __init__(self, window: tk.Tk):
        self.window = window
        self.port = tk.StringVar()
        self.activity = tk.StringVar(value="等待选择程序")
        self.values = {label: tk.StringVar(value="—") for label in ("ACC", "MR", "PC", "周期", "已提交")}
        self.events = Queue()
        self.stop = Event()
        self.commands = Queue()
        self.probing = False
        self.detected_port = None
        self.watch_values = {}
        self.watch_ready = False
        self.busy = False
        self.actions = []

        window.title("FPGA CPU 上位机")
        window.geometry("790x570")
        window.minsize(690, 520)
        window.option_add("*Font", ("Microsoft YaHei UI", 10))
        root = ttk.Frame(window, padding=22)
        root.pack(fill="both", expand=True)
        connection = ttk.Frame(root)
        connection.pack(fill="x")
        ttk.Label(connection, text="FPGA CPU", font=("Segoe UI", 22, "bold")).pack(side="left")
        self.refresh = ttk.Button(connection, text="刷新", command=lambda: self.refresh_ports(force_probe=True))
        self.refresh.pack(side="right")
        self.ports = ttk.Combobox(connection, textvariable=self.port, state="readonly", width=11)
        self.ports.pack(side="right", padx=6)
        self.ports.bind("<<ComboboxSelected>>", lambda _: self.refresh_ports())
        ttk.Label(connection, text="串口").pack(side="right")

        examples = ttk.LabelFrame(root, text="板载 CPU 测试", padding=10)
        examples.pack(fill="x", pady=(16, 8))
        for col, (title, description, filename, expected) in enumerate(EXAMPLES):
            examples.columnconfigure(col, weight=1, uniform="examples")
            card = ttk.Frame(examples, padding=(5, 2))
            card.grid(row=0, column=col, sticky="ew")
            button = ttk.Button(
                card, text=f"运行{title}",
                command=lambda f=filename, e=expected: self.start(ROOT / "examples" / f, e),
            )
            button.pack(fill="x")
            self.actions.append(button)
            ttk.Label(card, text=f"{description}   ·   预期 {expected}").pack(anchor="center", pady=(5, 0))

        files = ttk.Frame(root)
        files.pack(fill="x", pady=(3, 12))
        upload = ttk.Button(files, text="打开程序…", command=self.choose)
        upload.pack(side="left")
        self.actions.append(upload)
        ttk.Label(files, text="汇编 .asm / .s   ·   受限 C++ .cpp").pack(side="left", padx=10)
        self.stop_button = ttk.Button(files, text="停止运行", command=self.request_stop, state="disabled")
        self.stop_button.pack(side="right")

        results = ttk.LabelFrame(root, text="执行结果", padding=10)
        results.pack(fill="x")
        ttk.Label(results, textvariable=self.activity, wraplength=635).grid(
            row=0, column=0, columnspan=len(self.values), sticky="w", pady=(0, 7)
        )
        for col, (label, value) in enumerate(self.values.items()):
            results.columnconfigure(col, weight=1, uniform="registers")
            ttk.Label(results, text=label).grid(row=1, column=col)
            ttk.Label(results, textvariable=value, font=("Consolas", 13, "bold")).grid(row=2, column=col)

        self.watch = ttk.LabelFrame(root, text="Watch · CPU 寄存器", padding=8)
        controls = ttk.Frame(self.watch)
        controls.grid(row=0, column=0, columnspan=8, sticky="ew", pady=(0, 6))
        self.step_button = ttk.Button(controls, text="微操作步进", state="disabled",
                                      command=lambda: self.debug_command("step"))
        self.step_button.pack(side="left")
        self.instruction_button = ttk.Button(controls, text="指令步进", state="disabled",
                                             command=lambda: self.debug_command("instruction"))
        self.instruction_button.pack(side="left", padx=(8, 0))
        self.resume_button = ttk.Button(controls, text="运行到结束", state="disabled",
                                        command=lambda: self.debug_command("resume"))
        self.resume_button.pack(side="left", padx=8)
        ttk.Label(self.watch, text="指令").grid(row=1, column=0, sticky="nw")
        self.instruction_value = ttk.Label(self.watch, text="—", wraplength=650)
        self.instruction_value.grid(row=1, column=1, columnspan=7, sticky="w", padx=(4, 0))
        ttk.Label(self.watch, text="微操作").grid(row=2, column=0, sticky="nw")
        self.micro_value = ttk.Label(self.watch, text="—", wraplength=650)
        self.micro_value.grid(row=2, column=1, columnspan=7, sticky="w", padx=(4, 0), pady=(2, 5))
        for index, (key, label, _) in enumerate(WATCH_FIELDS):
            row, col = divmod(index, 4)
            self.watch.columnconfigure(col * 2 + 1, weight=1)
            ttk.Label(self.watch, text=label).grid(row=row+3, column=col*2, sticky="w")
            value = ttk.Label(self.watch, text="—", font=("Consolas", 11), width=8)
            value.grid(row=row+3, column=col*2+1, sticky="w", padx=(4, 12))
            self.watch_values[key] = value
        self.last_watch = None

        log_frame = ttk.LabelFrame(root, text="下载与运行日志", padding=6)
        self.log_frame = log_frame
        log_frame.pack(fill="both", expand=True, pady=(10, 0))
        self.log = tk.Text(log_frame, height=5, state="disabled", wrap="word", borderwidth=0, padx=5)
        scroll = ttk.Scrollbar(log_frame, command=self.log.yview)
        self.log.configure(yscrollcommand=scroll.set)
        scroll.pack(side="right", fill="y")
        self.log.pack(fill="both", expand=True)
        window.protocol("WM_DELETE_WINDOW", self.close)
        self.closing = False
        self.refresh_ports()
        window.after(50, self.drain_events)

    def refresh_ports(self, *, force_probe=False):
        """重新枚举串口，优先选择 FTDI 的第一个端口。"""
        devices = sorted(list_ports.comports(), key=lambda port: port.device)
        names = [port.device for port in devices]
        self.ports.configure(values=names)
        if self.port.get() not in names:
            preferred = next((port.device for port in devices if port.vid == 0x0403), "")
            self.port.set(preferred or (names[0] if names else ""))
        for button in self.actions:
            button.configure(state="normal" if names and not self.probing and not self.busy else "disabled")
        if not names:
            self.activity.set("未检测到串口。连接板卡后点击刷新。")
        elif self.activity.get().startswith("未检测到串口"):
            self.activity.set("等待选择程序")

        if self.port.get() and not self.busy and not self.probing and (
            force_probe or self.port.get() != self.detected_port
        ):
            self.detected_port = self.port.get()
            self.probing = True
            self.show_capability(False)
            self.clear_watch()
            self.ports.configure(state="disabled")
            self.refresh.configure(state="disabled")
            for button in self.actions:
                button.configure(state="disabled")
            Thread(target=probe_board, args=(self.detected_port, self.events), daemon=True).start()
        elif not names:
            self.detected_port = None
            self.show_capability(False)

    def show_capability(self, enabled):
        if enabled and not self.watch.winfo_manager():
            self.watch.pack(before=self.log_frame, fill="x", pady=(10, 0))
            self.window.geometry("790x740")
        elif not enabled and self.watch.winfo_manager():
            self.watch.pack_forget()

    def set_debug_buttons(self, enabled):
        self.watch_ready = enabled
        for button in (self.step_button, self.instruction_button, self.resume_button):
            button.configure(state="normal" if enabled else "disabled")

    def clear_watch(self):
        self.last_watch = None
        self.instruction_value.configure(text="—")
        self.micro_value.configure(text="—")
        for value in self.watch_values.values():
            value.configure(text="—", foreground="")

    def debug_command(self, command):
        if self.watch_ready:
            self.set_debug_buttons(False)
            self.commands.put(command)

    def update_watch(self, snapshot, executed_car=None):
        """同步原始寄存器和由 CAR/IR/MBR 推导的调试说明。

        ``executed_car`` 仅由本窗口的“单步”按钮提供，表示本次快照之前
        刚刚走过的控制存储器行；普通轮询不可推断该信息。
        """
        if snapshot == self.last_watch and executed_car is None:
            return
        for key, _, width in WATCH_FIELDS:
            value = snapshot[key]
            changed = self.last_watch is not None and value != self.last_watch[key]
            self.watch_values[key].configure(
                text=f"{value:0{width}X}H" if width else str(int(value)),
                foreground="#1765a5" if changed else "",
            )
        self.instruction_value.configure(text=instruction_view(snapshot))
        self.micro_value.configure(text=micro_view(snapshot, executed_car))
        self.last_watch = snapshot

    def choose(self):
        """显示文件选择器，并把所选源文件交给后台任务。"""
        filename = filedialog.askopenfilename(
            parent=self.window, title="选择 CPU 程序",
            filetypes=[("CPU 程序", ("*.asm", "*.s", "*.cpp")), ("所有文件", "*.*")],
        )
        if filename:
            self.start(Path(filename))

    def append_log(self, message):
        """在只读日志框追加一条带本机时间的消息。"""
        self.log.configure(state="normal")
        self.log.insert("end", f"{time.strftime('%H:%M:%S')}  {message}\n")
        self.log.see("end")
        self.log.configure(state="disabled")

    def start(self, source: Path, expected: int | None = None):
        """锁定下载入口并创建一次后台运行任务。"""
        if self.busy or self.probing or not self.port.get():
            return
        self.busy = True
        self.stop.clear()
        self.commands = Queue()
        self.clear_watch()
        self.refresh.configure(state="disabled")
        self.ports.configure(state="disabled")
        for button in self.actions:
            button.configure(state="disabled")
        for value in self.values.values():
            value.set("—")
        self.activity.set(f"正在处理 {source.name}")
        self.append_log(f"打开 {source}")
        # daemon 线程不会阻止应用退出，close() 会先请求其停止。
        Thread(
            target=run_program, args=(self.port.get(), source, expected, self.events, self.stop, self.commands),
            daemon=True,
        ).start()

    def request_stop(self):
        """通知工作线程在下一轮状态轮询中发送 STOP。"""
        self.stop.set()
        self.set_debug_buttons(False)
        self.stop_button.configure(state="disabled")

    def show_result(self, status: CpuStatus, expected: int | None):
        """把板端最终快照格式化为人可读的寄存器和测试结论。"""
        for label, value in zip(self.values, (
            f"{status.acc} / {status.acc:04X}h", f"{status.mr} / {status.mr:04X}h",
            f"{status.pc:04X}h", f"{status.cycles:,}", f"{status.retired:,}",
        )):
            self.values[label].set(value)
        summary = TERMINAL_STATES.get(status.state, f"板端状态 {status.state}")
        if status.state == DONE and expected is not None:
            summary = "测试通过" if status.acc == expected else f"测试失败（预期 ACC = {expected}）"
        self.activity.set(summary)
        self.append_log(f"{summary} · ACC = {status.acc} · 运行编号 {status.run_id}")

    def drain_events(self):
        """每 50 ms 在 Tkinter 主线程清空工作线程的事件队列。"""
        while True:
            try:
                kind, data = self.events.get_nowait()
            except Empty:
                break
            if kind == "log":
                self.append_log(data)
            elif kind == "capability":
                self.show_capability(data)
            elif kind == "probe_finished":
                self.probing = False
                self.ports.configure(state="readonly")
                self.refresh.configure(state="normal")
                self.refresh_ports()
            elif kind == "watch":
                # 保留直接传快照的兼容形式，便于离线 GUI 测试。
                if isinstance(data, tuple):
                    self.update_watch(*data)
                else:
                    self.update_watch(data)
            elif kind == "debug_paused":
                if not self.stop.is_set():
                    self.activity.set("调试暂停 · 可单步或运行到结束")
                    self.set_debug_buttons(True)
                    self.stop_button.configure(state="normal")
            elif kind == "running":
                self.set_debug_buttons(False)
                self.activity.set("正在运行")
                self.stop_button.configure(state="normal" if not self.stop.is_set() else "disabled")
            elif kind == "result":
                self.show_result(*data)
            elif kind == "reset":
                self.activity.set("已复位 CPU，可重新下载程序")
                self.append_log(self.activity.get())
            elif kind == "error":
                self.activity.set("操作失败，请查看日志")
                self.append_log(data)
            elif kind == "finished":
                self.set_debug_buttons(False)
                self.busy = False
                if self.closing:
                    self.window.destroy()
                    return
                self.ports.configure(state="readonly")
                self.refresh.configure(state="normal")
                self.stop_button.configure(state="disabled")
                self.refresh_ports()
        self.window.after(50, self.drain_events)

    def close(self):
        """运行时先请求停机，空闲时立即销毁窗口。"""
        if self.busy:
            self.closing = True
            self.request_stop()
            self.activity.set("正在结束串口操作…")
        else:
            self.window.destroy()


if __name__ == "__main__":
    window = tk.Tk()
    Uploader(window)
    window.mainloop()
