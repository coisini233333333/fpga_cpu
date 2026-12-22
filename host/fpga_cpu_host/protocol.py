"""FPGA CPU UART 协议的无状态编解码器。

每个帧先由小端帧头 ``<BBIHH``、负载和 CRC-32/ISO-HDLC 组成，再经 COBS
编码，最后附一个零字节作为 UART 流中的帧边界。这里刻意不依赖串口库，
因此同一实现可用于实机客户端和纯内存单元测试。
"""
from __future__ import annotations

from dataclasses import dataclass
import struct
import zlib

VERSION = 1
# version(u8), type(u8), session_id(u32), sequence(u16), payload_bytes(u16)
HEADER = struct.Struct("<BBIHH")
CRC = struct.Struct("<I")
MAX_PAYLOAD = 256

# 主机发往 FPGA 的命令号。数值属于线协议，修改时须同步 image_loader.sv。
HELLO, BEGIN_LOAD, WRITE_BLOCK, END_LOAD, STATUS, READ_BLOCK, RUN, STOP, RESET, RESULT = range(1, 11)
DEBUG_RUN, DEBUG_STEP, DEBUG_READ, DEBUG_RESUME, DEBUG_INSTRUCTION = range(11, 16)
# FPGA 的统一应答帧和异步事件帧类型。
ACK, NACK, EVENT = 0x80, 0x81, 0x82


class ProtocolError(ValueError):
    """帧无法安全解码、校验或解释时抛出。"""
    pass


def cobs_encode(data: bytes) -> bytes:
    """对原始帧做 COBS 编码，返回值不含末尾零分隔符。

    COBS 让帧体中不再出现零字节，因此串口接收端可以以零字节切分帧，
    并在丢字节后从下一个分隔符恢复同步。
    """
    out = bytearray()
    code_index = 0
    out.append(0)
    code = 1
    for value in data:
        if value == 0:
            out[code_index] = code
            code_index = len(out)
            out.append(0)
            code = 1
        else:
            out.append(value)
            code += 1
            if code == 0xFF:
                out[code_index] = code
                code_index = len(out)
                out.append(0)
                code = 1
    out[code_index] = code
    return bytes(out)


def cobs_decode(data: bytes) -> bytes:
    """还原一个不含尾部分隔符的 COBS 帧，并检查码字边界。"""
    if not data:
        raise ProtocolError("empty COBS body")
    out = bytearray()
    pos = 0
    size = len(data)
    while pos < size:
        code = data[pos]
        if code == 0:
            raise ProtocolError("zero byte inside COBS body")
        pos += 1
        end = pos + code - 1
        if end > size:
            raise ProtocolError("COBS code exceeds input")
        out.extend(data[pos:end])
        pos = end
        if code != 0xFF and pos < size:
            out.append(0)
    return bytes(out)


@dataclass(frozen=True)
class Frame:
    """协议帧的逻辑表示。

    ``raw`` 生成参与 CRC 的二进制内容，``wire`` 再加 COBS 和零分隔符。
    ``session_id`` 和 ``seq`` 由客户端用于把重试应答与本次请求对应起来。
    """
    type: int
    session_id: int
    seq: int
    payload: bytes = b""
    version: int = VERSION

    def raw(self) -> bytes:
        """序列化为帧头、负载和 CRC，不进行 COBS 编码。"""
        if not 0 <= self.type <= 0xFF:
            raise ProtocolError("type outside u8")
        if not 0 <= self.session_id <= 0xFFFFFFFF:
            raise ProtocolError("session outside u32")
        if not 0 <= self.seq <= 0xFFFF:
            raise ProtocolError("sequence outside u16")
        if len(self.payload) > MAX_PAYLOAD:
            raise ProtocolError("payload exceeds 256 bytes")
        body = HEADER.pack(self.version, self.type, self.session_id, self.seq, len(self.payload)) + self.payload
        return body + CRC.pack(zlib.crc32(body) & 0xFFFFFFFF)

    def wire(self) -> bytes:
        """生成可直接写入 UART 的完整帧。"""
        return cobs_encode(self.raw()) + b"\x00"

    @classmethod
    def from_raw(cls, raw: bytes) -> "Frame":
        """校验长度和 CRC 后，从未编码帧构造对象。"""
        if len(raw) < HEADER.size + CRC.size:
            raise ProtocolError("frame too short")
        version, typ, session_id, seq, length = HEADER.unpack_from(raw)
        expected = HEADER.size + length + CRC.size
        if length > MAX_PAYLOAD or len(raw) != expected:
            raise ProtocolError("invalid payload length")
        (received_crc,) = CRC.unpack_from(raw, HEADER.size + length)
        calculated = zlib.crc32(raw[:HEADER.size + length]) & 0xFFFFFFFF
        if calculated != received_crc:
            raise ProtocolError("CRC-32/ISO-HDLC mismatch")
        if version != VERSION:
            raise ProtocolError(f"unsupported protocol version {version}")
        return cls(typ, session_id, seq, raw[HEADER.size:HEADER.size + length], version)

    @classmethod
    def from_wire(cls, encoded: bytes) -> "Frame":
        """接受带或不带零分隔符的 UART 帧。"""
        if encoded.endswith(b"\x00"):
            encoded = encoded[:-1]
        return cls.from_raw(cobs_decode(encoded))


def ack_payload(orig_type: int, status: int, body: bytes = b"") -> bytes:
    """构造 ACK/NACK 负载的固定前缀，供测试端或板端模型使用。"""
    return bytes((orig_type & 0xFF, status & 0xFF)) + body


def split_wire_frames(stream: bytes) -> tuple[list[Frame], bytes]:
    """解码流中所有完整帧，保留末尾尚未以零结束的残片。

    PySerial 的一次 ``read`` 与协议帧没有一一对应关系，所以客户端在每次
    收到字节后都用此函数累积并切分数据。
    """
    frames: list[Frame] = []
    while b"\x00" in stream:
        body, stream = stream.split(b"\x00", 1)
        if body:
            frames.append(Frame.from_wire(body))
    return frames, stream
