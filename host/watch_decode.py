"""课程核 Watch 的机器指令和微步骤显示。"""

OPCODES = {
    1:"STORE", 2:"LOAD", 3:"ADD", 4:"SUB", 5:"JMPGEZ", 6:"JMP", 7:"HALT",
    8:"MPY", 10:"AND", 11:"OR", 12:"NOT", 13:"SHIFTR", 14:"SHIFTL",
}
MEMORY_OPS = {2, 3, 4, 8, 10, 11, 12}
NO_OPERAND = {7, 13, 14}
MICROOPERATIONS = {
    0:"取指地址送 MAR", 1:"锁存指令 MBR ← iq",
    2:"拆分操作码和地址，PC 加 1", 4:"等待同步数据读", 5:"锁存数据 BR ← dq",
    6:"ACC ← BR", 7:"ACC ← ACC + BR", 8:"ACC ← ACC − BR",
    9:"有符号乘积写入 MR:ACC", 10:"ACC ← ACC AND BR", 11:"ACC ← ACC OR BR",
    12:"ACC ← NOT BR", 13:"ACC 逻辑右移", 14:"ACC 逻辑左移",
    15:"主存写入 ACC", 16:"ACC 非负时 PC ← MAR", 17:"PC ← MAR",
    18:"HALT 停机", 19:"故障停机",
}


def instruction_view(snapshot):
    if not snapshot["running"]:
        return "CPU 已停止"
    car, mbr = snapshot["car"], snapshot["mbr"]
    if car == 0:
        return f"准备取指 · PC={snapshot['pc']:02X}H"
    if car == 1:
        return f"等待锁存 · MAR={snapshot['mar']:02X}H"
    opcode, operand = mbr >> 8, mbr & 255
    mnemonic = OPCODES.get(opcode)
    if not mnemonic:
        return f"未知指令 · 机器码 {mbr:04X}H"
    if opcode not in NO_OPERAND:
        mnemonic += f" {operand:02X}H"
    return f"{mnemonic} · 机器码 {mbr:04X}H"


def micro_view(snapshot, previous_car=None):
    car = snapshot["car"]
    if not snapshot["running"]:
        return f"CPU 已停止 · CAR={car:02X}H"
    if car in (0, 1, 2):
        step = car + 1
    elif car in (4, 5):
        step = car
    elif car in range(6, 19):
        step = 6 if snapshot["ir"] in MEMORY_OPS else 4
    else:
        step = None
    position = f"待执行第 {step} 步" if step else "待执行"
    current = f"{position} · CAR={car:02X}H · {MICROOPERATIONS.get(car, '未定义微地址')}"
    return current if previous_car is None else f"步进前 CAR={previous_car:02X}H → {current}"
