"""编译工具可复用的公开 API。

包级接口提供汇编和镜像类型。需要 C++ 前端时，从 restricted_cpp 导入 compile_cpp。
"""

from .assembler import AsmError, AssembledImage, assemble_file, assemble_text

__all__ = ["AsmError", "AssembledImage", "assemble_file", "assemble_text"]
