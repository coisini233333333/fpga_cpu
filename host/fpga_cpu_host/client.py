"""面向 FPGA 装载器的停等式客户端。

每次仅发送一个请求，收到同一会话和序号的 ACK/NACK 后才进入下一命令。
超时重发同一帧，板端可据序号识别重复请求。PySerial 在真正打开物理端口时
才导入，以便仿真和单元测试无需安装串口驱动。
"""
from __future__ import annotations

from dataclasses import dataclass
import secrets
import struct
import time
import zlib
from typing import Protocol

from .protocol import *

# state(u8), run_id(u32), ACC/MR/PC(u16), cycles/retired(u32)
# 与 image_loader.sv 的 STATUS / RESULT 负载完全一致。
STATUS_BODY = struct.Struct("<BIHHHII")


class Transport(Protocol):
    """客户端要求的最小字节流接口，兼容 PySerial 与测试假串口。"""
    def write(self, data: bytes) -> int: ...
    def read(self, size: int = 1) -> bytes: ...


class HostError(RuntimeError):
    """板端拒绝命令或主机发现不一致状态时抛出。"""
    pass


@dataclass(frozen=True)
class CpuStatus:
    """STATUS 或 RESULT 命令返回的 CPU 可观察状态。"""
    state: int
    run_id: int
    acc: int
    mr: int
    pc: int
    cycles: int
    retired: int

    @classmethod
    def from_body(cls, body: bytes) -> "CpuStatus":
        """从已去除 ACK 前缀的固定长度响应负载解析状态。"""
        if len(body) != STATUS_BODY.size:
            raise HostError(f"invalid status length {len(body)}")
        return cls(*STATUS_BODY.unpack(body))


class FpgaClient:
    """一条串口上的会话和请求序号管理器。

    ``session_id`` 在每次 ``begin_load`` 时随机更新。除 ``HELLO`` 外，后续
    命令使用单调递增的 16 位 ``seq``，这样主机重发超时请求时，板端可以
    返回缓存的同一应答而不重复写主存或重复启动程序。
    """
    def __init__(self, transport: Transport, timeout_s: float = 1.0, retries: int = 3):
        self.transport = transport
        self.timeout_s = timeout_s
        self.retries = retries
        self.session_id = 0
        self.next_seq = 0
        self.profile: int | None = None
        self.debug_capable = False
        self.instruction_step_capable = False
        self._rx = b""
        self._pending: list[Frame] = []

    def _receive_one(self, deadline: float) -> Frame:
        """从字节流取出一帧，同时缓存同一批读到的后续帧。"""
        if self._pending:
            return self._pending.pop(0)
        while time.monotonic() < deadline:
            chunk = self.transport.read(256)
            if not chunk:
                time.sleep(0.002)
                continue
            self._rx += chunk
            frames, self._rx = split_wire_frames(self._rx)
            if frames:
                self._pending.extend(frames[1:])
                return frames[0]
        raise TimeoutError("timed out waiting for FPGA response")

    def _request(self, typ: int, payload: bytes = b"", *, session: int | None = None, seq: int | None = None) -> bytes:
        """发送一条命令，过滤无关帧并返回 ACK 的命令负载。

        ``EVENT`` 与过期会话或其他序号的应答都不会影响当前事务。只有超时和
        协议解析异常会触发重发，明确的 NACK 立即以 ``HostError`` 返回调用者。
        """
        sid = self.session_id if session is None else session
        request_seq = self.next_seq if seq is None else seq
        request = Frame(typ, sid, request_seq, payload)
        last_error: Exception | None = None
        for _ in range(self.retries):
            self.transport.write(request.wire())
            deadline = time.monotonic() + self.timeout_s
            try:
                while True:
                    response = self._receive_one(deadline)
                    if response.type == EVENT:
                        continue
                    if response.session_id != sid or response.seq != request_seq:
                        continue
                    if response.type not in (ACK, NACK) or len(response.payload) < 2 or response.payload[0] != typ:
                        continue
                    status = response.payload[1]
                    rejected = response.type == NACK or status != 0
                    consumed = not rejected or (typ != BEGIN_LOAD and status != 4)
                    if seq is None and typ != HELLO and consumed:
                        self.next_seq += 1
                    if rejected:
                        raise HostError(f"command 0x{typ:02X} rejected, status={status}")
                    return response.payload[2:]
            except (TimeoutError, ProtocolError) as error:
                last_error = error
        raise HostError(f"no response to command 0x{typ:02X}: {last_error}")

    def hello(self) -> int:
        """查询板端 CPU profile，HELLO 固定使用会话 0、序号 0。"""
        body = self._request(HELLO, session=0, seq=0)
        if len(body) < 1:
            raise HostError("HELLO ACK lacks profile byte")
        self.debug_capable = len(body) >= 2 and bool(body[1] & 1)
        self.instruction_step_capable = len(body) >= 2 and bool(body[1] & 2)
        self.profile = body[0]
        return self.profile

    def begin_load(self, entry_word: int, image: bytes) -> None:
        """创建一次装载事务，并发送入口、字数和整镜像 CRC。"""
        if len(image) == 0 or len(image) % 2:
            raise HostError("image must be non-empty and word aligned")
        words = len(image) // 2
        max_words = 256 if self.profile == 0 else 65520
        if words > max_words or not 0 <= entry_word < words:
            raise HostError("image or entry exceeds board profile limits")
        self.session_id = secrets.randbelow(0xFFFFFFFF) + 1
        self.next_seq = 1
        self._request(BEGIN_LOAD, struct.pack("<HHI", entry_word, words, zlib.crc32(image)))

    def write_image(self, image: bytes, block_data_bytes: int = 252) -> None:
        """按偶数字节块发送镜像，252 字节为 256 字节帧负载留下地址字段。"""
        if block_data_bytes <= 0 or block_data_bytes > 252 or block_data_bytes % 2:
            raise HostError("block data length must be even and at most 252")
        for offset in range(0, len(image), block_data_bytes):
            data = image[offset:offset + block_data_bytes]
            self._request(WRITE_BLOCK, struct.pack("<I", offset) + data)

    def end_load(self) -> None:
        """请求板端回读 BRAM 并核验 BEGIN_LOAD 声明的镜像 CRC。"""
        self._request(END_LOAD)

    def load(self, entry_word: int, image: bytes) -> None:
        """执行完整的 begin/write/end 三阶段下载。"""
        self.begin_load(entry_word, image)
        self.write_image(image)
        self.end_load()

    def status(self) -> CpuStatus:
        """读取当前运行状态，不改变 CPU 状态机。"""
        return CpuStatus.from_body(self._request(STATUS))

    def result(self) -> CpuStatus:
        """读取最终或当前寄存器和统计值。"""
        return CpuStatus.from_body(self._request(RESULT))

    def read_word(self, word_address: int) -> int:
        """读取主存一个 16 位字，供装载核验和调试使用。"""
        body = self._request(READ_BLOCK, struct.pack("<H", word_address))
        if len(body) != 2:
            raise HostError("READ_BLOCK response should contain one u16 word")
        return struct.unpack("<H", body)[0]

    def debug_run(self) -> None:
        """启动高级核并暂停在首个微步骤前。"""
        self._request(DEBUG_RUN)

    def debug_snapshot(self, *, step: bool = False, instruction: bool = False) -> dict[str, int | bool]:
        """读取课程核快照，也可先执行一个微操作或完成一条指令。"""
        if step and instruction:
            raise ValueError("Choose either a microstep or an instruction step")
        if instruction and not self.instruction_step_capable:
            raise HostError("The connected bitstream does not support instruction stepping")
        command = DEBUG_INSTRUCTION if instruction else DEBUG_STEP if step else DEBUG_READ
        body = self._request(command)
        if len(body) != 19:
            raise HostError(f"invalid debug snapshot length {len(body)}")
        state, acc, mr, pc, car, ir, mar, mbr, cm, br, flags, tick = struct.unpack(
            "<BHHHBBHHHHBB", body
        )
        return dict(state=state, acc=acc, mr=mr, pc=pc, car=car & 31, ir=ir, mar=mar,
                    mbr=mbr, br=br, uop=cm & 63, next_target=(cm >> 6) & 31,
                    next_kind=(cm >> 11) & 3, fault=bool(flags & 8), done=bool(flags & 4),
                    running=bool(flags & 2), cycles_low=tick)

    def debug_resume(self) -> None:
        """恢复连续运行。"""
        self._request(DEBUG_RESUME)

    def run(self) -> None: self._request(RUN)
    def stop(self) -> None: self._request(STOP)
    def reset(self) -> None: self._request(RESET)


def open_serial(port: str, baud: int = 115200) -> Transport:
    """按板端默认 115200 baud 打开物理 UART。"""
    try:
        import serial  # type: ignore
    except ImportError as error:
        raise HostError("physical UART requires pyserial: pip install pyserial") from error
    return serial.Serial(port, baudrate=baud, timeout=0.02, write_timeout=1)
