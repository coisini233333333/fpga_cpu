// 编译器端到端示例。源程序经 fpga_cc.py 转为高级版累加器指令。
// 预期最终 ACC 为 0x13BA，即十进制 5050，循环退出时 i 为 0xFFFF。
int16_t fpga_main() {
  // 所有局部变量由编译器分配为主存中的 16 位字。
  int16_t sum = 0;
  int16_t i = 100;

  // 有符号比较。i 等于零时仍执行一次，随后减为 -1 并退出。
  while (i >= 0) {
    sum = sum + i;
    i = i - 1;
  }
  return sum;
}
