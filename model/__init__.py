"""独立于 RTL 的 ISA 语义参考模型。"""

from .reference import CpuFault, CpuResult, ReferenceCpu
__all__ = ["CpuFault", "CpuResult", "ReferenceCpu"]
