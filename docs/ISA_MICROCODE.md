# ISA 与微程序约定 v0.1

状态：设计提案。本文用于审阅和后续实现，不是已存在的机器码规范实现。正式编码/微控制字段必须在 M0 冻结。

## 1. 课程 ISA

16位指令 `[15:8]=opcode, [7:0]=X`。地址是16位字的地址，不是字节地址。course 地址范围00H～FFH，PC/MAR为8位。ACC/BR/MBR为16位，IR为8位，MR保存32位乘积高16位。课件未列出MR细节框图，因指令表明确要求高位MR，将其列为必要寄存器而非新增通用寄存器。

| opcode | 指令 | 架构效果 |
|---|---|---|
| 01 | STORE X | M[X] ← ACC |
| 02 | LOAD X | ACC ← M[X] |
| 03 | ADD X | ACC ← (ACC + M[X]) mod 2^16 |
| 04 | SUB X | ACC ← (ACC - M[X]) mod 2^16 |
| 05 | JMPGEZ X | ACC[15]=0则PC←X，否则顺序后继 |
| 06 | JMP X | PC←X |
| 07 | HALT | 排空后停止，X要求为0 |
| 08 | MPY X | signed16(ACC) × signed16(M[X])，高16位MR、低16位ACC |
| 09 | 保留 | 未定义，故障停止 |
| 0A | AND X | ACC←ACC & M[X] |
| 0B | OR X | ACC←ACC \| M[X] |
| 0C | NOT X | **建议** ACC←~M[X]，见歧义说明 |
| 0D | SHIFTR | **建议** ACC逻辑右移1，X=0 |
| 0E | SHIFTL | **建议** ACC逻辑左移1并截断，X=0 |

NOT和移位必须评审：PDF指令表与第11页ALU描述不完全一致。推荐NOT依第11页对BR取反，移位依第11页对ACC；不能把推荐约定称作唯一课件原意。若最终采用移位M[X]再写ACC/写回M[X]，需同时更新微码、编译器、模型及测试，不能单改RTL。

course 顺序后继为8位PC+1（模256）；advanced旧指令顺序后继为16位PC+1，不截断至8位。旧指令直接地址在advanced中零扩展至16位。因此只对不依赖PC在FFH回绕的旧程序主张兼容。

PC启动地址、ACC、MR、BR、MBR、MAR及CAR复位值均为0。RAM不随CPU复位清零，由镜像加载明确初始化；course内存映射无MMIO劫持原有256字。复位与HALT可分离核外装载状态。

## 2. 高级版寻址扩展（建议编码，M0冻结）

advanced 以16位字地址访问65536字窗口。程序镜像对外以字节传输，host负责little-endian组字，奇数字节镜像拒绝。旧一字指令不变；新指令采用两字编码：首字高8位opcode、低8位必须0，次字为16位地址/立即值。分支必须落在指令首字。

| 拟opcode | 指令 | 效果 |
|---|---|---|
| 81 | STORE16 A | M[A]←ACC |
| 82 | LOAD16 A | ACC←M[A] |
| 83 | ADD16 A | ACC←ACC+M[A]，低16位 |
| 84 | SUB16 A | ACC←ACC-M[A]，低16位 |
| 85 | JMPGEZ16 A | 有符号ACC非负时跳转A |
| 86 | JMP16 A | 无条件跳转A |
| 88 | MPY16 A | 与MPY相同，但地址16位 |
| 8A/8B/8C | AND16/OR16/NOT16 A | 对应旧逻辑操作的宽地址形式 |
| 90 | LDI V | ACC←V，直接装载16位立即值 |
| 91 | LDIND P | ACC←M[M[P]]，P为指针变量的字地址 |
| 92 | STIND P | M[M[P]]←ACC |
| 93 | STMR A | M[A]←MR |

其余保留并fault-stop。不加入通用寄存器文件ISA、CALL/RET或OS中断指令作为本期硬门槛。受限非递归函数采用编译期内联，循环变量/局部量静态分配；并非声称已经具备完整通用ABI。若未来引入调用栈，需要新的ISA版本，而不能隐藏为“编译器自然支持”。

高级MMIO拟占字地址FFF0～FFFF，仅提交点可访问；RAM可装载范围0000～FFEF，镜像字节数上限131040。两字指令不能跨进入MMIO窗口。间接访存也做同样范围、类型和权限检查，结果地址不截断为8位。

高级取指越出允许代码段或落入指令次字产生故障；PC顺序溢出停止报错，禁止取到MMIO。镜像保存合法执行区域和指令边界信息，汇编/链接静态检查，硬件具体采用边界位图还是受限跳转目标验证在M0裁决。若不实现硬件边界位图，必须把“禁止跳到次字”降为软件约束并以非法指令/取指区域保护兜底，不伪称硬件已检查。

## 3. 微指令设计

### course控制字

CM至少包含控制位、next_kind、next_target；CAR位宽由完整微程序地址数推导。课程示例C0～C10保留含义：CAR加一/译码分派/回0，MBR取内存，IR取MBR高8位，MAR取低8位，PC加一，BR取MBR，ACC清零，ACC加BR，MAR取PC。STORE、SUB、逻辑、移位、跳转、乘法、HALT所需额外控制必须逐项解释其必要性，不任意插入临时寄存器。

CM读出到微指令缓冲后执行，不能同拍误把新旧微指令混用。同步RAM有明确request/wait/capture节拍；load示例中的“MAR赋值后读取Memory[MAR]”必须拆拍，不能使用旧MAR。高级版本共享内存封装但不要求微地址相同。

### advanced微操作展开

微码字段至少包含 `uop_kind, src_sel[2], dst_sel, addr_sel, end_macro, next_kind, next_target`。物理标签在重命名时绑定，不直接固化在ROM。源选择可以引用“本宏进入前的ACC/MR版本”“本宏临时T0/T1”“立即值”；临时符号是宏私有引用，不共享硬件全局临时寄存器。

advanced的CAR转移只允许由opcode/静态模板结构决定，不等待ACC值、RAM响应或乘法完成。动态条件一律成为带依赖标签的后端微操作，执行/提交时处理；前端仅因队列/资源背压或明确的分支/store屏障停顿。course的传统控制序列可以有运行时等待和微地址条件转移，不能把它原封不动用作高级前端。

| 机器指令 | 微码示例 | 提交效果 |
|---|---|---|
| LOAD X | LD X→T0；MOV T0→ACC_new | 更新ACC映射 |
| ADD X | LD X→T0；ADD ACC_old,T0→ACC_new | 更新ACC映射 |
| STORE X | ST_INTENT X,ACC_old | 仅ROB头发存储写 |
| MPY X | LD X→T0；SMUL ACC_old,T0→ACC_new,MR_new | ACC/MR原子更新 |
| NOT X | LD X→T0；NOT T0→ACC_new | 更新ACC映射 |
| JMPGEZ X | BRANCH_IF_NONNEG ACC_old,X | 序列化更新PC |
| HALT | SERIAL_HALT | 排空后生成正常结果事件 |

LOAD在高级微码中可使用MOV，不必机械执行course的ACC清零再加BR；它仍由CM决定执行序列并需证明架构等价。每个模板需提供控制字段、依赖边、资源上界和末条标志，微码生成器检查未定义临时引用、多重定义、漏结束、不可达/无限循环。

## 4. 真实乱序的验收例

```text
LOAD A       ; 形成ACC版本p1
MPY B        ; 读取p1，产生p2(ACC)和p3(MR)，长延迟
LOAD C       ; 不依赖p2，产生新的ACC版本p4
ADD D        ; 依赖p4，产生p5
HALT
```

在测试将乘法延迟设为至少12拍、且访存已满足顺序约束的条件下，年轻LOAD/MOV或ADD必须能够在乘法完成前发射/完成；但退休顺序仍与源程序一致。没有把后续LOAD绑定到旧ACC才可能通过该测试。延迟注入仅用于确定性测试，不作为硬件性能数据。

执行开始/完成/提交trace必须携带宏编号和微操作编号。只看到多个流水级有值、或多个UART响应先后不同，都不足以证明乱序。反例测试还应确认连续ADD的ACC真依赖不能越过。
