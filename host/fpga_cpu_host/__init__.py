"""公开帧类型与解码异常，导入协议工具时无需打开串口。"""

from .protocol import Frame, ProtocolError

__all__ = ["Frame", "ProtocolError"]
