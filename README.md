# Fish Keeper Ultra · FPGA 智能水族箱

这是 Fish Keeper Ultra 小组课设的修缮版。工程以 Cyclone IV E EP4CE6E22C8 和 50 MHz 时钟为目标，读取水温、环境照度和浮球水位，控制加热、补光和补水，并在 OLED 上显示读数。

- 温度来自 DS18B20 的 1-Wire 暂存器。CRC 错误、断开或读数过期时关闭加热，OLED 显示无效读数。
- BH1750 通过开漏 I²C 读取照度，具备应答检测、超时与重试。
- 加热使用 25.0 °C 到 25.5 °C 的滞回区间，具备低水位互锁及 60 秒通电上限。浮球经 50 ms 消抖，补水上限为 15 秒。补光门槛为 100 lx。

## 运行验证

安装 Python 3.10+ 和 Icarus Verilog，将 `iverilog` 与 `vvp` 加入 PATH，从仓库根目录运行：

```text
python -B sim/run_tests.py --output build/simulation
```

也可以用 `--iverilog-bin <directory>` 指定 Icarus 的工具目录。每次运行使用新的输出目录。

| 测试 | 验证内容 |
| --- | --- |
| 控制逻辑 | 40 项断言，覆盖复位、温度滞回、加热及补水限时、温度失效和浮球消抖。 |
| 传感器通信 | BH1750 正常采样、I²C 故障和恢复。DS18B20 正负温度、无应答、CRC 及无效数据检测。 |
| 顶层信号链 | 从模拟传感器引脚到执行器输出和 OLED，解码得到 24.0 °C、50 lx，并验证读数失效后的占位符。 |
| OLED 与按键 | 50 MHz 系统时钟下的 5 MHz SPI 上限，以及按键关闭和恢复显示。 |

[仿真报告与输入 SHA-256](evidence/simulation/summary.json) · [通用综合](evidence/synthesis-generic/summary.json) · [Cyclone IV E 映射](evidence/synthesis-cyclone-iv/summary.json)

可用下列命令复跑 Yosys 结构检查和实验性器件映射：

```text
python -m pip install -r tools/requirements-synthesis.txt
python -B tools/synth_check.py --output build/yosys-generic
python -B tools/synth_check.py --cyclone-iv-map --output build/yosys-cyclone-iv
```

## 工程和烧录

[Quartus 工程](project/fishkeeper.qpf)包含引脚分配和 50 MHz 主时钟约束。安装支持 Cyclone IV 的 Quartus 后，可以用下列命令构建：

```text
python -B tools/build_quartus.py --output build/quartus
```

板卡、接线和上板验收见[部署说明](docs/DEPLOYMENT.md)。本版已通过数字仿真和 Yosys 综合检查，Quartus 布局布线、新固件生成和实物烧录尚未验证。

`bcd_8421.v` 保留其 EmbedFire 源文件署名。
