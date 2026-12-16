from __future__ import annotations
import sys, unittest, zlib
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
sys.path[:0]=[str(ROOT/"host"),str(ROOT/"compiler"),str(ROOT)]
from fpga_cpu_host.protocol import *
from fpga_cpu_host.client import FpgaClient, HostError, STATUS_BODY
from fpga_cpu_compiler.assembler import assemble_text
from model.reference import ReferenceCpu

class ProtocolTests(unittest.TestCase):
 # 以下单元测试不需要硬件，用伪串口板卡验证客户端的封包、序号和错误路径。
 def test_crc_and_cobs_with_zeros(self):
  # 有零字节的负载是 COBS 编码边界情况。
  self.assertEqual(zlib.crc32(b"123456789") & 0xffffffff,0xCBF43926)
  f=Frame(BEGIN_LOAD,0x01020304,7,b"\0one\0two")
  self.assertEqual(Frame.from_wire(f.wire()),f)
 def test_bad_crc_rejected(self):
  # 接收端必须在 CRC 错误时拒绝原始帧。
  raw=bytearray(Frame(HELLO,0,0).raw());raw[-1]^=1
  with self.assertRaises(ProtocolError): Frame.from_raw(bytes(raw))
 def test_course_sum_reference(self):
  # 确认协议依赖的参考 CPU 与课程 ISA 的基本算术一致。
  image=assemble_text('''\n.entry s\ns: LOAD a\nADD b\nHALT\na: .word 3\nb: .word 4\n''')
  cpu=ReferenceCpu("course");cpu.load_words(image.words,image.entry_word);r=cpu.run()
  self.assertTrue(r.halted);self.assertEqual(r.acc,7)
 def test_signed_multiply_mr(self):
  # 乘法的高半部分是可观察架构状态 MR。
  image=assemble_text('''\nLOAD a\nMPY b\nHALT\na: .word -6\nb: .word 5\n''')
  cpu=ReferenceCpu();cpu.load_words(image.words);r=cpu.run();self.assertEqual(r.acc,0xffe2);self.assertEqual(r.mr,0xffff)
 def test_loader_payloads_and_monotonic_session(self):
  # 伪板卡记录请求，检查 BEGIN 负载格式和命令序号递增。
  class Board:
   def __init__(self): self.rx=b"";self.seen=[]
   def write(self,data):
    request=Frame.from_wire(data);self.seen.append(request)
    body=b""
    if request.type==HELLO: body=b"\x01"
    elif request.type in (STATUS,RESULT): body=STATUS_BODY.pack(3,9,1,2,3,4,5)
    self.rx+=Frame(ACK,request.session_id,request.seq,ack_payload(request.type,0,body)).wire();return len(data)
   def read(self,size=1): out,self.rx=self.rx,b"";return out
  board=Board();client=FpgaClient(board)
  self.assertEqual(client.hello(),1)
  with self.assertRaises(HostError): client.begin_load(7,b"\x34\x12\x78\x56")
  client.begin_load(1,b"\x34\x12\x78\x56")
  self.assertEqual(board.seen[0],Frame(HELLO,0,0,b"")); begin=board.seen[1]
  self.assertEqual((begin.type,begin.seq), (BEGIN_LOAD,1));self.assertNotEqual(begin.session_id,0)
  self.assertEqual(begin.payload[:4],b"\x01\x00\x02\x00"); self.assertEqual(client.status().run_id,9)
  self.assertEqual(board.seen[-1].seq,2)

 def test_nack_consumption_matches_loader(self):
  # NACK 也消费序号，避免主机在恢复后重复使用同一个序号。
  class Board:
   def write(self,data):
    request=Frame.from_wire(data)
    code=2 if request.seq==2 else 4
    payload=ack_payload(request.type,code)
    self.rx=Frame(NACK,request.session_id,request.seq,payload).wire()
    return len(data)
   def read(self,size=1): out,self.rx=self.rx,b"";return out
  client=FpgaClient(Board())
  client.session_id,client.next_seq=123,2
  with self.assertRaises(HostError): client.run()
  self.assertEqual(client.next_seq,3)
  with self.assertRaises(HostError): client.status()
  self.assertEqual(client.next_seq,3)

if __name__=="__main__": unittest.main()
