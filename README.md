# lean-driver · 用 Lean 4 验证和生成 Linux 驱动

lean-driver 是一个用 Lean 4 编写、验证并生成 Linux 内核驱动的框架。设备方先写出驱动应满足的行为规约，开发者或 AI Agent 据此实现驱动逻辑并提供证明。框架检查证明，再将驱动逻辑与 Linux 接口结合，生成 C 源码。

项目使用 [Lean 4.19.0](lean-toolchain)，目标内核为 **Linux 7.1.8**，集成测试运行在 ARM64 上。

- **编写 USB 驱动**可以先跑通下面的数位板示例，再按[设备协议选择驱动类型](#为自己的-usb-设备编写驱动)。已有绑定覆盖所需操作时，只需编写两个 Lean 文件。
- **了解框架实现**可以先看[系统架构](#系统架构)，再跟着一份[数位板报告](#从-usb-报告到-linux-输入事件)看驱动如何解码和上报事件，也可以查看 [8 个内置驱动](#内置驱动)的证明和生成源码。

## 快速开始

以下命令均在仓库根目录执行。生成示例和运行本地检查都无需内核源码、QEMU 或真实设备。

### 生成一个 USB 数位板驱动

准备 Python 3.9 或更高版本，以及 Lean 4.19.0 和 Lake。使用 `elan` 时，仓库的 `lean-toolchain` 会指定版本。手动安装时，将工具链的 `bin` 目录加入 `PATH`。

```sh
lean --version
lake --version
scripts/usb-driver build examples/usb/tablet
ls build/usb/lean-usb-tablet/
```

看到 `Checked lean-usb-tablet (interrupt-input)` 表示检查和生成成功。输出目录由模型中的驱动名决定。

| 文件 | 用途 |
| --- | --- |
| `lean-usb-tablet.c` | Linux 驱动源码，包含 USB 接口匹配、报告解码和 Input 事件上报 |
| `Kbuild` | 供内核构建系统编译外部模块 |
| `manifest.json` | 记录输入文件和 C 源码的 SHA-256、所需内核配置、相关定理及信任假设 |

要查看生成的解码逻辑，可以在 `build/usb/lean-usb-tablet/lean-usb-tablet.c` 中搜索 `lean_report`，对照下面的[数位板示例](#从-usb-报告到-linux-输入事件)阅读。

### 检查整个仓库

另需 GNU Make 4.3 或更高版本、支持 C11 和 UBSan 的宿主机编译器、pthread 及 Linux 用户态头文件（含 `linux/input-event-codes.h`）。

```sh
make check
```

`make check` 包含下列四项，也可以单独运行其中一项。

| 命令 | 检查内容 |
| --- | --- |
| `make proof` | 构建 Lean 库，检查证明和公理依赖 |
| `make check-generated` | 将 `build/rendered/` 中的生成结果与 [generated/](generated/) 和 [USB 能力表](docs/usb/capabilities.json) 逐字节比较 |
| `make host-test` | 在 UBSan 下运行[宿主机测试](tests/host/)，对比生成的 C 和 Lean 模型的返回值、事件轨迹及协议行为 |
| `make usb-author-test` | 构建 USB 示例，检查错误设备包会被拒绝，并运行离线接口索引测试 |

修改 Lean 定义后，如果生成结果的变化符合预期，运行 `make generate` 更新内置 C 文件和 USB 能力表，再运行 `make check`。请直接修改生成器或 Lean 源文件，手工编辑的生成结果会被覆盖。

## 工作原理

### 系统架构

双线框标出 Lean 证明覆盖的部分。左侧展示寄存器回调如何转换为 C 子集的抽象语法树（AST），右侧展示 USB 设备规约如何约束驱动实现。两条路径可以组合。图中从设备模型到 Linux 绑定的源码路径均相对于 [`Driver/`](Driver/)。

```text
┌───────────────────────┐   ┌───────────────────────┐   ┌───────────────────────┐
│       设备模型        │   │      子系统契约       │   │    Linux 内核模型     │
├───────────────────────┤   ├───────────────────────┤   ├───────────────────────┤
│       Hardware/       │   │      Subsystems/      │   │   Linux/Model.lean    │
│ 寄存器、DMA、报告格式 │   │ 操作、事件、状态转移  │   │  资源、锁、访问条件   │
└───────────┬───────────┘   └───────────┬───────────┘   └───────────┬───────────┘
            ▼                           ▼                           ▼
╔═══════════════════════════════════════════════════════════════════════════════╗
║                         Lean 4   驱动实现与形式化证明                         ║
╟───────────────────────────────────────┬───────────────────────────────────────╢
║            寄存器回调 DSL             │          USB 设备规约与实现           ║
║  Core/  +  Drivers/                   │  Agent/Usb.lean                       ║
║  GPIO、EDU DMA、OHCI 端口等           │  内置 USB 目标或独立设备包            ║
║  Expr / Stmt / Callback               │  DeviceSpec + VerifiedDriver          ║
║  算术、MMIO、DMA 原语                 │  报告解码、命令序列、收发策略         ║
║  ↓  Backend/Lowering.lean             │  ↓  按设备类型检查实现与证明          ║
║  C 子集 AST   Backend/CSubset.lean    │  满足所选 USB 契约的程序              ║
║  证明返回值、状态与事件轨迹等价       │  证明解码结果、队列上界等性质         ║
╟───────────────────────────────────────┴───────────────────────────────────────╢
║  Proofs/    设备行为、DMA 所有权、请求取消与排空、挂起与恢复                  ║
║  公理审计   Proofs/Audit.lean  +  Agent/Usb/Audit.lean                        ║
╚═══════════════════════════════════════╤═══════════════════════════════════════╝
──────────────────  证明边界  ───  C 文本与手写模板需另行验证  ──────────────────
                                        ▼
┌───────────────────────────────────────────────────────────────────────────────┐
│                            C 源码生成与 Linux 绑定                            │
├───────────────────────────────────────┬───────────────────────────────────────┤
│  Backend/EmitC.lean                   │  Linux/ 下的手写 C 模板               │
│  打印 C 表达式、回调与锁操作          │  注册设备、管理请求、处理断开与恢复   │
├───────────────────────────────────────┴───────────────────────────────────────┤
│     按目标组合代码    emitPlatform  /  AsyncDma.emit  /  Linux.Usb.render     │
└───────────────────────────────────────┬───────────────────────────────────────┘
                                        ▼
┌───────────────────────────────────────────────────────────────────────────────┐
│                                构建入口与输出                                 │
├───────────────────────────────────────┬───────────────────────────────────────┤
│  内置驱动   make generate             │  USB 包   scripts/usb-driver build    │
│  Driver/Targets.lean                  │  UsbDevice.lean + UsbDriver.lean      │
│  Main.lean                            │  scripts/usb/Render.lean              │
│  generated/   8 个 C 驱动             │  build/usb/<名称>/   C、Kbuild、清单  │
└───────────────────────────────────────┴───────────────────────────────────────┘
                                        ▼
┌───────────────────────────────────────────────────────────────────────────────┐
│                                  验证与测试                                   │
├───────────────────────────────────────┬───────────────────────────────────────┤
│  本地检查   make check                │  内核集成   make qemu                 │
│  证明审计、产物比对、USB 包测试       │  Linux 7.1.8 / ARM64 内核与模块       │
│  tests/host/   C 与 Lean 差分测试     │  tests/qemu/   虚拟设备集成测试       │
└───────────────────────────────────────┴───────────────────────────────────────┘
```

内置 USB 鼠标和独立数位板示例共用 [`interrupt-input` 绑定](Driver/Linux/Usb/Input.lean)。[字段生成器](Driver/Linux/Input.lean)根据各自的字段定义生成 `lean_report` 和输入能力声明，[中断传输模板](Driver/Linux/Usb/Interrupt.lean)负责提交和取消请求、挂起与恢复。Lean 证明了[生命周期模型的安全性质](Driver/Proofs/UsbStreamLifecycle.lean)。模板能否在 Linux 中实现这些行为，仍需通过代码审查和测试来核对。

### 从 USB 报告到 Linux 输入事件

QEMU 的 USB 数位板通过中断 IN 端点发送按键、坐标和滚轮信息。以 [UsbDriver.lean](examples/usb/tablet/UsbDriver.lean) 中的测试报告 `15 34 12 78 56 ff` 为例，驱动应将这 6 个字节解码为一帧 Linux 输入事件。

| 报告字节（十六进制） | 解码规则 | 上报结果 |
| --- | --- | --- |
| `15` | 低 5 位分别表示左键、右键、中键和两个侧键 | 左键、中键和第二个侧键按下，其余松开 |
| `34 12` | X 坐标，低字节在前 | `ABS_X = 4660` |
| `78 56` | Y 坐标，低字节在前 | `ABS_Y = 22136` |
| `ff` | 滚轮增量，按有符号 8 位整数解释 | `REL_WHEEL = -1` |

1. **定义设备规约**。[UsbDevice.lean](examples/usb/tablet/UsbDevice.lean) 指定设备 `0627:0001`、接口 0 和端点 1。`expected` 定义期望的事件顺序，并规定两个坐标超过 32767 时取 32767。
2. **实现并证明解码器**。[UsbDriver.lean](examples/usb/tablet/UsbDriver.lean) 用 `fields` 描述字段。例如 `.absolute16 .x (idx 1) (idx 2) ⟨32767, by decide⟩` 指定 X 坐标的低字节、高字节和上限。`correct` 证明对任意 6 字节的报告前缀，解码结果都与 `expected` 一致。
3. **生成并接入 Linux**。[USB 生成器](Driver/Linux/Usb/Generate.lean) 将解码器与[中断传输](Driver/Linux/Usb/Interrupt.lean)和 [Input 绑定](Driver/Linux/Usb/Input.lean)组合成 C 驱动。传输完成时，`lean_complete` 通过 `lean_deliver` 检查状态和长度。通过检查后，`lean_report` 上报各字段并调用 `input_sync` 结束这一帧。

### 证明覆盖到哪里

- [USB 输入定理](Driver/Proofs/UsbInput.lean)保证模型中交付的事件符合规约。对这个数位板，传输失败、报告短于 6 字节或长于 8 字节时都不会上报事件。例如，去掉示例末尾的 `ff` 后，驱动会丢弃整份报告。
- [输入流生命周期证明](Driver/Proofs/UsbStreamLifecycle.lean)覆盖挂起、复位、关闭和断开等状态下的请求管理。具体假设见[生命周期说明](docs/usb/stream-lifecycle.md)。
- [USB 设备包审计](Driver/Agent/Usb/Audit.lean)和[仓库证明审计](Driver/Proofs/Audit.lean)只允许依赖 `propext`、`Quot.sound` 和 `Classical.choice` 三条公理，含 `sorry` 的证明无法通过审计。

**证明以设备和内核模型为前提。** 规约是否忠实于设备协议仍需人工审查。C 文本生成、Linux 绑定模板、编译工具链、内核调度和真实硬件行为都在上述证明范围之外。宿主机测试、内核编译和 QEMU 测试分别检查这些环节中的部分行为。

## 为自己的 USB 设备编写驱动

先根据设备协议列出匹配条件、端点、传输方向、错误处理和预期的 Linux 接口。用 `list` 查能力名称，再把所有必需能力一起交给 `plan`。例如数位板需要匹配接口、从中断端点接收数据并上报输入事件。

```sh
scripts/usb-driver list
scripts/usb-driver plan match-interface interrupt-in input-events
scripts/usb-driver describe interrupt-input --json
```

这三条命令只需 Python。上例匹配 `interrupt-input`。每个设备包选择一种驱动类型（profile），它决定可用操作、需要证明的性质和 Linux 绑定。

| 类型与指南 | 适用场景 | 示例包 |
| --- | --- | --- |
| [`interrupt-input`](docs/usb/input.md) | 从一个 Interrupt IN 端点读取固定格式的报告，上报按键或坐标 | [数位板](examples/usb/tablet/)、[音量键](examples/usb/volume-buttons/) |
| [`commands`](docs/usb/commands.md) | 通过 sysfs 触发固定的 Control、Bulk 或 Interrupt 传输序列并校验响应 | [批量回环](examples/usb/bulk-loopback/)、[中断命令](examples/usb/interrupt-command/) |
| [`packet-channel`](docs/usb/channel.md) | 通过字符设备收发 Bulk 数据包，共享有界请求队列 | [并发包通道](examples/usb/packet-channel/) |
| [`serial`](docs/usb/serial.md) | 使用一对 Bulk 端点，通过 Linux USB Serial 接入 TTY | [串口](examples/usb/serial/) |
| [`hid-keys`](docs/usb/hid-keys.md) | 让 Linux HID 解析报告，将指定用途码映射为按键 | [HID 按键](examples/usb/hid-keys/) |
| [`cdc-ethernet`](docs/usb/ecm.md) | 通过 CDC 双接口和 usbnet 收发以太网帧，按帧长和 EtherType 过滤 | [CDC ECM](examples/usb/ecm/) |
| [`pci-ohci`](docs/usb/ohci.md) | 实现根集线器端口回调，复用 Linux 原生 OHCI 传输引擎 | [PCI OHCI](examples/usb/ohci/) |

### 分开编写规约与实现

1. 设备方根据 `describe` 的说明，在新目录的 `UsbDevice.lean` 中导入 `Driver.Agent.Usb`，定义 `usbDevice : DeviceSpec`。用协议中的成功和失败样例审查规约，避免用待验证的实现定义期望结果。
2. 运行 `context` 检查规约，把输出交给驱动作者或 Agent。它包含模型源码、Lean 接口、证明要求和带 `--device-sha256` 的构建命令，可用于确认交接后规约文件未变。
3. 驱动作者在同目录的 `UsbDriver.lean` 中导入 `UsbDevice`，定义 `usbDriver : VerifiedDriver usbDevice`，提供实现和证明。运行 `build` 生成驱动，无需修改仓库的目标列表、Makefile 或 C 模板。

下面用数位板示例演示后两步。`context` 只需要设备文件，`build` 会检查两个文件。构建过程会执行 Lean 代码，请只使用可信来源的设备包。

```sh
scripts/usb-driver context examples/usb/tablet --json
scripts/usb-driver build examples/usb/tablet
```

如果 `plan` 找不到覆盖全部需求的类型，扩展框架前请记录缺少的操作、执行上下文、资源生命周期及一次典型交互的步骤。即使[内核声明索引](docs/usb/inventory/README.md)收录了某个符号，驱动作者能否使用它仍取决于所选绑定。Gadget、UDC、Type-C、DWC3 和存储协议已有 [Lean 模型](Driver/Subsystems/Usb/)，目前尚不支持生成这些子系统的完整驱动。详见 [USB 角色说明](docs/usb/roles.md)。

更多示例见 [USB 驱动作者指南](docs/usb/README.md)。查询 Linux 接口时，可结合[操作契约](docs/usb/operations/README.md)、[回调契约](docs/usb/callbacks.md)和[用户态 ABI 索引](docs/usb/abi/README.md)离线查阅。

```sh
python3 scripts/usb-inventory.py query usb_submit_urb --contracts
python3 scripts/usb-abi.py query authorized --list
```

## 内置驱动

[Driver/Targets.lean](Driver/Targets.lean) 组装内置目标，[Main.lean](Main.lean) 输出驱动源码和测试所需的文件。下表列出每个目标在模型中验证的部分行为。

| 驱动与证明 | 验证内容 | 生成源码 |
| --- | --- | --- |
| [PL061 GPIO](Driver/Proofs/PL061.lean) | 改变目标线的方向和电平不影响其他线，越界线号不触发寄存器访问 | [pl061_gpio.c](generated/pl061_gpio.c) |
| [SBSA 看门狗](Driver/Proofs/Wdt.lean) | 启停、喂狗和超时设置，拒绝零秒和计数溢出 | [sbsa_wdt.c](generated/sbsa_wdt.c) |
| [PL031 RTC](Driver/Proofs/Rtc.lean) | 读取保留计数器状态，设置后在计数推进前可读回原值 | [pl031_rtc.c](generated/pl031_rtc.c) |
| [PL011 UART](Driver/Proofs/Uart.lean) | 单字节接收、空队列处理和发送轮询超时 | [pl011_uart.c](generated/pl011_uart.c) |
| [轮询 SPI](Driver/Proofs/Spi.lean) | 单字节传输、最后一次轮询就绪和超时 | [poll_spi.c](generated/poll_spi.c) |
| [PCI EDU DMA](Driver/Proofs/Edu.lean) | 单引擎 DMA 的缓冲区所有权、中断确认和 32 位数据回环 | [edu_dma.c](generated/edu_dma.c) |
| [USB Boot 鼠标](Driver/Proofs/UsbMouse.lean) | 按键与相对位移解码，丢弃传输失败或长度异常的报告 | [usb_mouse.c](generated/usb_mouse.c) |
| [PCI OHCI](Driver/Proofs/OHCI.lean) | 读取根端口状态，只清除指定的变化位 | [ohci_usb.c](generated/ohci_usb.c) |

对于用[寄存器操作语言](Driver/Core/Language.lean)实现的回调，[等价性定理](Driver/Proofs/Equivalence.lean)证明源程序和转换后的 C 子集语法树具有相同的返回值、最终状态和事件轨迹。[通用安全定理](Driver/Proofs/Safety.lean)还覆盖模型中的锁配对、访问次数上界和 Platform 驱动探测失败时的资源回滚。

### 新增内置目标

1. 在 [Hardware](Driver/Hardware/) 中定义设备模型，选择或扩展 [Subsystems](Driver/Subsystems/) 下的行为契约和 [Linux](Driver/Linux/) 下的绑定。
2. 在 [Drivers](Driver/Drivers/) 中实现设备逻辑，在 [Proofs](Driver/Proofs/) 中证明所需性质，确保[审计入口](Driver/Proofs/Audit.lean)直接或间接导入新证明。
3. 在 [Targets.lean](Driver/Targets.lean) 中注册目标。Platform 驱动加入 `bindings`，专用绑定加入 `sources`。将输出文件名加入 [Makefile](Makefile) 的 `FILES`。
4. 补充 [Lean 测试用例](Driver/Tests/)、[宿主机测试](tests/host/)及适用的 [QEMU 测试](tests/qemu/)，运行 `make generate` 和 `make check`。

内置的 [USB Boot 鼠标](Driver/Hardware/UsbMouse.lean)与数位板共用 `interrupt-input` 绑定。鼠标的[解码器](Driver/Drivers/UsbMouse.lean)只读取前 3 个字节，分别上报按键状态、X 轴相对位移和 Y 轴相对位移。可对照[解码证明](Driver/Proofs/UsbMouse.lean)和[生成的 C 源码](generated/usb_mouse.c)阅读。

## 内核构建与集成测试

### 将数位板示例编译为模块

`scripts/usb-driver build` 生成源码和构建文件。要得到 `.ko`，请将 `KERNEL_OUT` 指向已构建的 ARM64 Linux 7.1.8 内核输出目录。内核须启用模块支持、USB 和 Input，并提供所需的导出符号。

```sh
make -C "$KERNEL_OUT" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
  M="$PWD/build/usb/lean-usb-tablet" modules
```

生成的 `lean-usb-tablet.ko` 位于同一设备包输出目录。加载前请确认目标内核与构建配置匹配，并检查设备是否已被其他驱动绑定。

### 在 QEMU 中运行测试

**请使用可写、可丢弃的内核源码副本。** [测试脚本](tests/qemu/run.sh)会将驱动和测试代码复制进 `KERNEL_SRC` 并修改其中的 Makefile。即使另设 `KERNEL_OUT`，源码树也会被改写。

除本地检查依赖外，还需内核构建工具、`aarch64-linux-gnu-gcc` 和配套静态 libc、`fdtget`、`fdtput`，以及支持 QMP、`virt`、`xlnx-versal-virt` 和脚本所列设备的 `qemu-system-aarch64`。

```sh
make qemu KERNEL_SRC=/tmp/qemu/linux-7.1.8 JOBS=8
```

该命令先执行 `make check`，再构建内核和 11 个 USB 示例模块，在两种机型上测试选定的驱动和协议路径。测试涵盖 GPIO 读写、DMA 回环、USB 断开与重新绑定、挂起恢复及双角色切换。默认日志目录为 `build/qemu/lean-driver-test/`。

### 检查接口索引与实板配置

以下命令使用另一份干净的 Linux 7.1.8 源码。第一条重新核对 USB 声明和用户态 ABI 索引，并运行本地检查默认跳过的源码相关测试。第二条为 NanoPC-T6（RK3588）构建 ARM64 内核镜像和设备树，默认输出到 `build/usb-nanopc-t6/`。

```sh
make usb-inventory-check KERNEL_SRC=/tmp/pristine/linux-7.1.8
make usb-nanopc-t6 KERNEL_SRC=/tmp/pristine/linux-7.1.8 JOBS=8
```

[实板构建脚本](drivers/usb/build-nanopc-t6.sh)检查 Linux 原生 USB 驱动和设备树连接。若只需将 [USB 配置片段](drivers/usb/stack.config)合入已有的板级 `.config`，可运行 `make usb-config KERNEL_SRC=源码目录 KERNEL_OUT=构建目录`。板上可用 [hardware-test.sh](drivers/usb/hardware-test.sh) 查看 Type-C 角色、读取主机模式下的 USB 存储设备，或在设备模式下导出只读镜像供对端校验。
