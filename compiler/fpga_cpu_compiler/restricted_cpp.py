"""将单入口教学语言编译为累加器汇编，整数表达式按目标机的 16 位规则求值。"""
from __future__ import annotations
from contextlib import contextmanager
from dataclasses import dataclass
import re
from typing import Iterable


class CompileError(ValueError):
    """输入不属于受支持子集或无法安全生成目标 ISA 时抛出的错误。"""

    pass

# 正则一次识别注释、标识符、整数、双字符运算符和单字符标点。
TOKEN = re.compile(r"\s*(?:(//[^\n]*)|([A-Za-z_][A-Za-z0-9_]*)|(0[xX][0-9a-fA-F]+|\d+)|(==|!=|<=|>=|&&|\|\||<<|>>|\+\+|--|[{}();,=+\-*/&|^~!<>]))")
TYPE_WORDS = {"int16_t", "uint16_t", "bool"}

def lex(source: str) -> list[str]:
    """删除空白和行注释，将源码转换为解析器消费的记号序列。"""
    out=[]; pos=0
    while pos < len(source):
        match=TOKEN.match(source,pos)
        if not match:
            if source[pos:].strip() == "": break
            raise CompileError(f"invalid character near offset {pos}")
        pos=match.end()
        if match.group(1): continue
        out.append(next(group for group in match.groups()[1:] if group is not None))
    return out

class Parser:
    """递归下降解析器，产出只含元组、字符串和整数的简单 AST。"""

    def __init__(self, tokens: list[str]): self.t=tokens; self.i=0
    def peek(self, value: str | None = None) -> str | bool | None:
        """查看下一个记号，给定 value 时返回是否匹配。"""
        item=self.t[self.i] if self.i<len(self.t) else None
        return item == value if value is not None else item
    def take(self, value: str | None = None) -> str:
        """消费一个记号，并在预期值不符时给出上下文错误。"""
        item=self.peek()
        if item is None or (value is not None and item != value): raise CompileError(f"expected {value or 'token'}, got {item!r}")
        self.i += 1; return str(item)
    def program(self):
        # Only fpga_main is executable in v0.1; forbidding other functions makes
        # static allocation and no-call ABI explicit rather than silently wrong.
        ret=self.take()
        if ret not in TYPE_WORDS: raise CompileError("fpga_main must return int16_t, uint16_t, or bool")
        if self.take() != "fpga_main": raise CompileError("entry function must be named fpga_main")
        self.take("("); self.take(")")
        body=self.block()
        if self.peek() is not None: raise CompileError("only one fpga_main function is supported")
        return ret, body
    def block(self):
        """解析花括号包围的语句序列。"""
        self.take("{"); statements=[]
        while not self.peek("}"): statements.append(self.statement())
        self.take("}"); return ("block",statements)
    def statement(self):
        """按起始记号分派声明、控制流和赋值语句。"""
        item=self.peek()
        if item == "{": return self.block()
        if item in TYPE_WORDS: return self.decl(True)
        if item == "if":
            self.take(); self.take("("); cond=self.expr(); self.take(")"); yes=self.statement(); no=None
            if self.peek("else"): self.take(); no=self.statement()
            return ("if",cond,yes,no)
        if item == "while":
            self.take(); self.take("("); cond=self.expr(); self.take(")"); return ("while",cond,self.statement())
        if item == "for":
            self.take(); self.take("(")
            init = None if self.peek(";") else (self.decl(False) if self.peek() in TYPE_WORDS else self.assign(False))
            self.take(";"); cond=None if self.peek(";") else self.expr(); self.take(";")
            step=None if self.peek(")") else self.assign(False); self.take(")")
            return ("for",init,cond,step,self.statement())
        if item == "return": self.take(); e=self.expr(); self.take(";"); return ("return",e)
        if item in ("break","continue"): self.take(); self.take(";"); return (str(item),)
        return self.assign(True)
    def decl(self, semicolon: bool):
        """解析局部变量声明。for 的初始化部分不自带分号。"""
        typ=self.take(); name=self.take()
        if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*",name): raise CompileError("bad variable name")
        expr=("num",0)
        if self.peek("="): self.take(); expr=self.expr()
        if semicolon: self.take(";")
        return ("decl",typ,name,expr)
    def assign(self, semicolon: bool):
        """解析赋值或单变量自增、自减。"""
        name=self.take()
        if self.peek("++") or self.peek("--"):
            direction=self.take(); expr=("bin","+" if direction=="++" else "-",("var",name),("num",1))
        else:
            self.take("="); expr=self.expr()
        if semicolon: self.take(";")
        return ("assign",name,expr)
    PRECEDENCE={"||":1,"&&":2,"|":3,"^":4,"&":5,"==":6,"!=":6,"<":7,"<=":7,">":7,">=":7,"<<":8,">>":8,"+":9,"-":9,"*":10}
    def expr(self, minimum=1):
        """按 PRECEDENCE 使用 Pratt 风格循环构建左结合表达式树。"""
        token=self.take()
        if token in ("-","~","!"): left=("un",token,self.expr(11))
        elif token == "(": left=self.expr(); self.take(")")
        elif re.fullmatch(r"0[xX][0-9a-fA-F]+|\d+",token): left=("num",int(token,0))
        elif token in ("true","false"): left=("num",1 if token=="true" else 0)
        elif re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*",token): left=("var",token)
        else: raise CompileError(f"unexpected expression token {token!r}")
        while True:
            op=self.peek(); precedence=self.PRECEDENCE.get(str(op),0)
            if precedence < minimum: break
            self.take(); left=("bin",str(op),left,self.expr(precedence+1))
        return left

@dataclass
class RestrictedCppOutput:
    """前端输出。汇编文本刻意保留给用户和测试程序审阅。"""
    assembly: str
    profile: str

class Generator:
    """将 AST 变换为以 ACC 为表达式结果寄存器的汇编代码。"""
    def __init__(self, profile: str, return_type: str):
        self.profile=profile; self.code=[]; self.data={}; self.variables={}; self.number=0; self.loops=[]
        self.return_type = return_type
        self.declared_here: set[str] = set()
    @contextmanager
    def scope(self):
        """进入词法作用域，退出时恢复外层变量可见性。"""
        outer_variables, outer_names = self.variables, self.declared_here
        self.variables = outer_variables.copy()
        self.declared_here = set()
        try:
            yield
        finally:
            self.variables, self.declared_here = outer_variables, outer_names
    def scoped_statement(self, node):
        """在一个新的词法作用域中生成单条语句。"""
        with self.scope():
            self.statement(node)
    def label(self, stem="L"):
        """生成全局唯一的内部标签，避免用户变量名冲突。"""
        self.number+=1; return f"__{stem}_{self.number}"
    def emit(self, line):
        """追加一行汇编文本。"""
        self.code.append(line)
    def data_word(self, stem, value=0):
        """为局部变量、常量或中间值分配一个静态主存字。"""
        label=self.label(stem); self.data[label]=value & 0xffff; return label
    def const(self,value):
        """分配常量字。当前实现不合并相同常量，生成结果易于追踪。"""
        return self.data_word("c",value)
    def temp(self):
        """分配保存表达式中间值的临时主存字。"""
        return self.data_word("t",0)
    def unsigned_expr(self, node):
        """The restricted language has no implicit host-sized promotions.
        A uint16 variable carries unsigned comparison semantics through its
        basic arithmetic tree; mixed signed/unsigned comparisons are rejected.
        """
        if node[0] == "var":
            if node[1] not in self.variables: return False
            return self.variables[node[1]][0] == "uint16_t"
        if node[0] == "num": return node[1] > 0x7fff
        if node[0] == "un": return False
        if node[0] == "bin": return self.unsigned_expr(node[2]) and self.unsigned_expr(node[3])
        return False
    def op(self, base):
        """选择课程版短操作码或高级版 16 位地址操作码。"""
        return base if self.profile=="course" else (base+"16" if base in {"STORE","LOAD","ADD","SUB","JMPGEZ","JMP","MPY","AND","OR","NOT"} else base)
    def load(self,l): self.emit(f"{self.op('LOAD')} {l}")
    def store(self,l): self.emit(f"{self.op('STORE')} {l}")
    def jump(self,l): self.emit(f"{self.op('JMP')} {l}")
    def jgez(self,l): self.emit(f"{self.op('JMPGEZ')} {l}")
    def set_bool(self, truth, done): self.load(self.const(1 if truth else 0)); self.jump(done)
    def expression(self,node):
        """生成一个表达式，并保证返回时其 16 位值在 ACC 中。"""
        tag=node[0]
        if tag=="num": self.load(self.const(node[1])); return
        if tag=="var":
            if node[1] not in self.variables: raise CompileError(f"use of undeclared variable '{node[1]}'")
            self.load(self.variables[node[1]][1]); return
        if tag=="un":
            op,node2=node[1],node[2]
            if op=="!": self.boolean(node2, True); return
            self.expression(node2); temp=self.temp(); self.store(temp)
            if op=="-": self.load(self.const(0)); self.emit(f"{self.op('SUB')} {temp}")
            elif op=="~": self.emit(f"{self.op('NOT')} {temp}")
            else: raise CompileError(f"unsupported unary {op}")
            return
        if tag!="bin": raise CompileError("bad expression tree")
        op,left,right=node[1:]
        if op in ("==","!=","<","<=",">",">="):
            lu,ru=self.unsigned_expr(left),self.unsigned_expr(right)
            if lu != ru and (left[0] == "var" or right[0] == "var"):
                raise CompileError("mixed int16_t/uint16_t comparison requires an explicit supported conversion")
            self.compare(left,right,op,lu or ru); return
        if op in ("&&","||"):
            evaluate_right = self.label("logic_rhs")
            short_circuit = self.label("logic_short")
            done = self.label("logic_end")
            if op == "&&":
                self.branch_nonzero(left, evaluate_right, short_circuit)
            else:
                self.branch_nonzero(left, short_circuit, evaluate_right)
            self.emit(f"{short_circuit}:")
            self.set_bool(op == "||", done)
            self.emit(f"{evaluate_right}:")
            self.boolean(right)
            self.emit(f"{done}:")
            return
        if op in ("<<",">>"):
            if right[0]!="num" or not 0<=right[1]<=15: raise CompileError("shift amount must be compile-time 0..15")
            self.expression(left)
            for _ in range(right[1]): self.emit("SHIFTL" if op=="<<" else "SHIFTR")
            return
        self.expression(left); a=self.temp(); self.store(a); self.expression(right); b=self.temp(); self.store(b)
        if op in ("+","*","&","|"):
            self.emit(f"{self.op({'+':'ADD','*':'MPY','&':'AND','|':'OR'}[op])} {a}")
        elif op=="-": self.load(a); self.emit(f"{self.op('SUB')} {b}")
        elif op=="^":
            # a xor b = (a|b) & ~(a&b)
            self.load(a); self.emit(f"{self.op('OR')} {b}"); both=self.temp(); self.store(both)
            self.load(a); self.emit(f"{self.op('AND')} {b}"); andv=self.temp(); self.store(andv)
            self.emit(f"{self.op('NOT')} {andv}"); self.emit(f"{self.op('AND')} {both}")
        else: raise CompileError(f"unsupported binary {op}")
    def branch_nonzero(self, node, yes, no):
        """将任意整数表达式转为到 yes/no 的控制流，不额外保留布尔值。"""
        self.expression(node); ge=self.label("ge"); self.jgez(ge); self.jump(yes)
        self.emit(f"{ge}:"); self.emit(f"{self.op('SUB')} {self.const(1)}"); self.jgez(yes); self.jump(no)
    def boolean(self,node,invert=False):
        """生成规范布尔值 0 或 1，并把它留在 ACC。"""
        yes,no,done=self.label("true"),self.label("false"),self.label("booldone")
        self.branch_nonzero(node,yes,no); self.emit(f"{yes}:"); self.set_bool(not invert,done); self.emit(f"{no}:"); self.set_bool(invert,done); self.emit(f"{done}:")
    def compare(self,left,right,op,unsigned):
        """比较两个值并将结果正规化为 0 或 1。

        先按符号位分区，只有同符号时再相减，从而避免有符号减法溢出
        造成的错误比较结果。
        """
        # Sign-partition comparison prevents the signed a-b overflow bug.
        self.expression(left); a=self.temp(); self.store(a); self.expression(right); b=self.temp(); self.store(b)
        lt,eq,gt,done=self.label("lt"),self.label("eq"),self.label("gt"),self.label("cmpdone")
        aneg,apos,dosub,diffge=self.label("aneg"),self.label("apos"),self.label("dosub"),self.label("diffge")
        self.load(a); self.jgez(apos); self.jump(aneg)
        # Different signs decide immediately.  For equal signs, subtraction is
        # safe: its signed result cannot overflow within either sign partition.
        self.emit(f"{aneg}:"); self.load(b); self.jgez(gt if unsigned else lt); self.jump(dosub)
        self.emit(f"{apos}:"); self.load(b); self.jgez(dosub); self.jump(lt if unsigned else gt)
        self.emit(f"{dosub}:"); self.load(a); self.emit(f"{self.op('SUB')} {b}"); self.jgez(diffge); self.jump(lt)
        self.emit(f"{diffge}:"); self.emit(f"{self.op('SUB')} {self.const(1)}"); self.jgez(gt); self.jump(eq)
        want={"==": {eq}, "!=": {lt,gt}, "<": {lt}, "<=": {lt,eq}, ">": {gt}, ">=": {gt,eq}}[op]
        for label in (lt,eq,gt): self.emit(f"{label}:"); self.set_bool(label in want,done)
        self.emit(f"{done}:")
    def statement(self,node):
        """为一棵语句 AST 生成汇编，维护作用域和循环跳转目标。"""
        kind=node[0]
        if kind=="block":
            with self.scope():
                for s in node[1]:
                    self.statement(s)
        elif kind=="decl":
            _,typ,name,expr=node
            if name in self.declared_here: raise CompileError(f"duplicate variable '{name}'")
            slot=self.data_word("v_"+name)
            self.boolean(expr) if typ=="bool" else self.expression(expr)
            self.variables[name]=(typ,slot)
            self.declared_here.add(name)
            self.store(slot)
        elif kind=="assign":
            _,name,expr=node
            if name not in self.variables: raise CompileError(f"assignment to undeclared variable '{name}'")
            typ,slot=self.variables[name]
            self.boolean(expr) if typ=="bool" else self.expression(expr)
            self.store(slot)
        elif kind=="if":
            _,cond,yes,no=node; ly,le=self.label("if_yes"),self.label("if_end"); ln=self.label("if_no") if no else le
            self.branch_nonzero(cond,ly,ln); self.emit(f"{ly}:"); self.scoped_statement(yes); self.jump(le)
            if no: self.emit(f"{ln}:"); self.scoped_statement(no)
            self.emit(f"{le}:")
        elif kind=="while":
            _,cond,body=node; start,end,body_label=self.label("while"),self.label("while_end"),self.label("while_body")
            self.emit(f"{start}:"); self.branch_nonzero(cond,body_label,end); self.emit(f"{body_label}:")
            self.loops.append((end,start)); self.scoped_statement(body); self.loops.pop(); self.jump(start); self.emit(f"{end}:")
        elif kind=="for":
            with self.scope():
                _,init,cond,step,body=node
                if init: self.statement(init)
                start,end,body_l,step_l=self.label("for"),self.label("for_end"),self.label("for_body"),self.label("for_step")
                self.emit(f"{start}:"); self.branch_nonzero(cond or ("num",1),body_l,end); self.emit(f"{body_l}:")
                self.loops.append((end,step_l)); self.scoped_statement(body); self.loops.pop(); self.emit(f"{step_l}:")
                if step: self.statement(step)
                self.jump(start); self.emit(f"{end}:")
        elif kind=="break":
            if not self.loops: raise CompileError("break outside loop")
            self.jump(self.loops[-1][0])
        elif kind=="continue":
            if not self.loops: raise CompileError("continue outside loop")
            self.jump(self.loops[-1][1])
        elif kind=="return":
            self.boolean(node[1]) if self.return_type=="bool" else self.expression(node[1])
            self.emit("HALT")
        else: raise CompileError(f"unsupported statement {kind}")
    def finish(self, tree):
        """在代码区前加入入口标签，在代码区后附加全部静态数据字。"""
        self.emit(".entry start"); self.emit("start:"); self.statement(tree); self.emit("HALT")
        for label,value in self.data.items(): self.emit(f"{label}: .word 0x{value:04X}")
        return "\n".join(self.code)+"\n"

def compile_cpp(source: str, profile: str="course") -> RestrictedCppOutput:
    """编译一段受限 C++ 源码为目标 profile 对应的汇编文本。"""
    if profile not in ("course","advanced"): raise CompileError("profile must be course or advanced")
    return_type,tree=Parser(lex(source)).program(); generator=Generator(profile,return_type)
    asm=generator.finish(tree)
    return RestrictedCppOutput(asm,profile)
