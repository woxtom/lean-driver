# Lean 4 → Linux 驱动原型

使用同一套 Lean 指令语言生成六个 Linux 7.1.8 ARM64 内建驱动。GPIO、WDT、RTC 和 UART 在 QEMU 外设模型上运行。SPI 通过 guest 的 Linux SPI core 访问 ivshmem 提供的试验寄存器。USB 将生成的 OHCI 驱动接入 Linux usbcore，并提供覆盖主机、设备端、存储、DWC3、Type-C 和角色切换的内核配置与 Lean 规约。设备树使用 `lean-demo,*` 匹配测试设备。

## 项目原理与系统架构

本项目是一个基于 **Lean 4 (v4.19.0)** 的**形式化验证 Linux 内核设备驱动研发与代码生成框架**。通过将硬件事务模型、Linux 子系统规约、内核资源与锁契约以及驱动实现统一在 Lean 4 中建模，实现从高层规约到可运行 C 驱动源码的端到端验证闭环。

### 核心设计原理

1. **同源双路输出（Single Source of Truth）**：[`Driver/Targets.lean`](Driver/Targets.lean) 中组装的驱动目标同时作为证明入口（[`Driver.lean`](Driver.lean)）和代码生成入口（[`Main.lean`](Main.lean)），确保**被形式化证明的回调逻辑与生成的 C 代码严格同源**。
2. **受限 DSL 与防 UB 编译降级**：驱动逻辑使用确定性的源语言 `Expr`/`Stmt` 编写（循环仅允许有界 `Stmt.repeatN` 以保证终止性）。编译器后端（[`Lowering.lean`](Driver/Backend/Lowering.lean)）在降级到受限 C 子集 AST（[`CSubset.lean`](Driver/Backend/CSubset.lean)）时，自动插入移位边界三元保护（防止 `>= 32` 移位 UB）以及基于 `u64` 宽运算的算术溢出检查（`Stmt.checked`）。
3. **前置条件守卫与锁分离**：回调结构 `Callback` 将参数合法性检查（`precondition`）置于获取自旋锁之前；安全定理保证非法输入在加锁和触发任何 MMIO 事务前立即返回错误码，合法执行则严格满足 `lock :: accesses ++ [unlock]` 的锁配对与静态 MMIO 次数上界（`mmioBound`）。
4. **两级验证互补与零公理审计**：
   - **形式化证明层**：通过通用编译等价定理（`lowerEquivalence` / `callbackEquivalence`）将源 DSL 上的设备功能与安全证明无损传递至 C AST，并由 [`Audit.lean`](Driver/Proofs/Audit.lean) 在编译期扫描全库定理，拒绝 `sorry` 及 Lean 标准公理之外的任何自定义公理。
   - **动态测试层**：通过宿主 GCC + UBSan 差分测试（比对 Lean 解释器计算的期望轨迹）和 QEMU ARM64 Linux 7.1.8 全系统集成测试，覆盖 C 文本打印器（[`EmitC.lean`](Driver/Backend/EmitC.lean)）、C 编译器及 Linux 内核 ABI 胶水代码的信任边界。

### 全局编译与形式化验证架构图

```text
  ┌─────────────────────────┐    ┌─────────────────────────┐    ┌─────────────────────────┐
  │   硬件事务模型层        │    │   子系统行为规约层      │    │   Linux 内核与 ABI 层   │
  │   Driver/Hardware/      │    │   Driver/Subsystems/    │    │   Driver/Linux/         │
  ├─────────────────────────┤    ├─────────────────────────┤    ├─────────────────────────┤
  │ • MmioDevice (read/write│    │ • Gpio.lean (方向/电平) │    │ • Model.lean (锁/devres)│
  │   32位事务与读副作用)   │    │ • Usb.lean (端口规约)  │    │ • Platform / PCI 包装器 │
  │ • PL061 / SBSA / PL031  │    │ • 输入/输出与状态转移   │    │ • Gpio / Wdt / Rtc /    │
  │   PL011 / SPI / OHCI    │    │   高层契约 (Satisfies)  │    │   Uart / Spi / OHCI ABI │
  └────────────┬────────────┘    └────────────┬────────────┘    └────────────┬────────────┘
               │                              │                              │
               │ 硬件状态转移                 │ 规约目标                     │ 参数/资源/锁契约
               ▼                              ▼                              ▼
  ╔═══════════════════════════════════════════════════════════════════════════════════════╗
  ║                             Lean 4 形式化核心与证明边界                               ║
  ║                                                                                       ║
  ║  ┌───────────────────────────────────────┐      ┌──────────────────────────────────┐  ║
  ║  │ 1. 驱动实现与源语言 (Core & Drivers)  │      │ 3. 形式化证明层 (Driver/Proofs/) │  ║
  ║  ├───────────────────────────────────────┤      ├──────────────────────────────────┤  ║
  ║  │ • DSL: Expr / Stmt / Callback         │      │ • 设备功能定理 (PL061/Wdt/Rtc/   │  ║
  ║  │   (assign, load, store, ite, repeatN, │─────▶│   Uart/Spi/OHCI.lean)            │  ║
  ║  │    checked溢出保护, ret, fail)        │ 证明 │   证明 runCallback 满足子系统规约│  ║
  ║  │ • 源解释器: Semantics.lean (run)      │      │                                  │  ║
  ║  │ • 6 个驱动实现: Driver/Drivers/*.lean │      │ • 通用安全定理 (Safety.lean)     │  ║
  ║  └───────────────────┬───────────────────┘      │   - probe 失败自动回滚 devres    │  ║
  ║                      │                          │   - lock :: MMIO :: unlock 配对  │  ║
  ║                      │ Lowering.lean            │   - MMIO 次数受 mmioBound 限制   │  ║
  ║                      │ (移位防UB / u64溢出检查  │                                  │  ║
  ║                      │  / repeatN 转 forDown)   │ • 编译等价定理 (Equivalence.lean)│  ║
  ║                      ▼                          │   cRun (lower s) = run s         │  ║
  ║  ┌───────────────────────────────────────┐      │   cCall (lowerCallback cb)       │  ║
  ║  │ 2. 受限 C 子集 AST (Backend/CSubset)  │─────▶│     = runCallback cb             │  ║
  ║  ├───────────────────────────────────────┤ 等价 │                                  │  ║
  ║  │ • AST: CExpr / CStmt / CFunction      │ 传递 │ • 公理审计器 (Audit.lean)        │  ║
  ║  │ • C 语义解释器: cEval / cRun / cCall  │      │   拒绝 sorry 与非标准公理        │  ║
  ║  └───────────────────┬───────────────────┘      └──────────────────────────────────┘  ║
  ╚══════════════════════╪════════════════════════════════════════════════════════════════╝
                         │
  =======================╪==================== [信任边界 Trust Boundary] ==================
                         │
                         │ Targets.lean + EmitC.lean + Main.lean (代码打印与 Wrapper 组装)
                         ▼
  ┌───────────────────────────────────────────────────────────────────────────────────────┐
  │                            生成的 C 源码产物 (generated/)                             │
  │    pl061_gpio.c │ sbsa_wdt.c │ pl031_rtc.c │ pl011_uart.c │ poll_spi.c │ ohci_usb.c   │
  └──────────────────────┬───────────────────────────────────────────┬────────────────────┘
                         │                                           │
                         ▼                                           ▼
  ┌─────────────────────────────────────────────┐ ┌───────────────────────────────────────┐
  │ 宿主差分测试 (tests/host/)                  │ │ QEMU 全系统集成测试 (tests/qemu/)     │
  ├─────────────────────────────────────────────┤ ├───────────────────────────────────────┤
  │ • CoreCases.lean 导出 32 个用例的期望轨迹   │ │ • 编译进 Linux 7.1.8 ARM64 内核       │
  │ • GCC + UBSan (-fsanitize=undefined) 编译   │ │ • qemu-system-aarch64 启动测试 init   │
  │ • 逐事件比对返回值、锁状态与 MMIO 读写序列  │ │ • 验证 UAPI / 回环 / USB 存储 / 重绑定│
  └─────────────────────────────────────────────┘ └───────────────────────────────────────┘
```

### 单个驱动内部结构与运行时数据流

以下用生成的 platform 驱动 `generated/pl061_gpio.c` 展示运行时调用结构。USB 主控制器使用后文的 PCI HCD wrapper。

```text
                     Linux 内核子系统 (gpiolib / watchdog / rtc / serial / spi / usbcore)
                                      │
          ┌───────────────────────────┼───────────────────────────┐
          │ 1. 生命周期管理 (Probe / Remove)                      │ 2. 运行时操作回调 (Ops)
          ▼                                                       ▼
┌───────────────────────────────────────────┐   ┌───────────────────────────────────────────┐
│        Linux Wrapper: lean_probe()        │   │     Linux ABI Adapter: lean_direction_*() │
├───────────────────────────────────────────┤   ├───────────────────────────────────────────┤
│ 对应 Lean 模型: dispatchProbe (Model.lean)│   │ • 从内核结构体提取 struct lean_device *d  │
│                                           │   │ • 参数类型归一化 (如 int value -> !!value)│
│  [Step 1] platform_get_resource()         │   └─────────────────────┬─────────────────────┘
│           检查对齐 (4B) 与孔径大小        │                         │
│  [Step 2] devm_kzalloc()     -> 分配私有区│                         ▼
│  [Step 3] devm_ioremap_resource() -> MMIO │   ┌───────────────────────────────────────────┐
│  [Step 4] spin_lock_init()   -> 锁置 idle │   │     Generated Guard & Lock: *_core()      │
│  [Step 5] devm_*_register()  -> 注册回调表│   ├───────────────────────────────────────────┤
│                                           │   │ 对应 Lean 模型: runCallback / cCall       │
│  * 任一步骤失败 -> devres 自动逆序回滚    │   │                                           │
└───────────────────────────────────────────┘   │  1. Precondition Guard (无锁快速失败):    │
                                                │     if (!(v0 < 8)) return -EINVAL;        │
                                                │  2. 加锁:                                 │
                                                │     spin_lock_irqsave(&d->lock, flags);   │
                                                │  3. 调用核心逻辑:                         │
                                                │     ret = *_core_body(d, v0, v1);         │
                                                │  4. 解锁并返回:                           │
                                                │     spin_unlock_irqrestore(&d->lock, ...);│
                                                └─────────────────────┬─────────────────────┘
                                                                      │
                                                                      ▼
                                                ┌───────────────────────────────────────────┐
                                                │     Generated Core DSL: *_core_body()     │
                                                ├───────────────────────────────────────────┤
                                                │ 对应 Lean 模型: run / cRun                │
                                                │                                           │
                                                │ • 局部变量计算 (u32 模算术 / 安全移位)    │
                                                │ • Checked 算术 (u64 溢出检测 -> -ERANGE)  │
                                                │ • 有界轮询 (for 递减循环 -> -ETIMEDOUT)   │
                                                │ • 寄存器读写: readl(d->base + ofs)        │
                                                │               writel(val, d->base + ofs)  │
                                                └─────────────────────┬─────────────────────┘
                                                                      │ MMIO 总线事务
                                                                      ▼
                                                ┌───────────────────────────────────────────┐
                                                │   QEMU 外设硬件 / MmioDevice 状态机       │
                                                │   (PL061 / SBSA / PL031 / PL011 /         │
                                                │    ivshmem SPI / PCI OHCI Root Hub)       │
                                                └───────────────────────────────────────────┘
```

### 核心模块依赖拓扑 (`Driver/`)

```text
                        Driver/Hardware/MMIO.lean
                                   │
                 ┌─────────────────┴─────────────────┐
                 ▼                                   ▼
      Driver/Core/Language.lean          Driver/Hardware/*.lean
                 │                        (PL061, SBSA, PL031,
                 ▼                         PL011, PollingSPI, OHCI)
       Driver/Linux/Model.lean                       │
                 │                                   ▼
                 ▼                        Driver/Subsystems/*.lean
      Driver/Core/Semantics.lean             (Gpio.lean, Usb.lean)
                 │                                   │
        ┌────────┴────────┐                          ▼
        ▼                 ▼               Driver/Drivers/*.lean
  CSubset.lean            │                 (6 个驱动 Stmt 实现)
        │                 │                          │
        ▼                 ▼                          ▼
  Lowering.lean    Driver/Proofs/         Driver/Linux/*.lean
        │         Equivalence.lean         (各子系统 Wrapper)
        │                 │                          │
        ▼                 ▼                          ▼
   EmitC.lean      Safety.lean ─────────▶ Driver/Proofs/*.lean
        │                                  (6 个驱动正确性证明)
        │                                            │
        ▼                                            ▼
Driver/Targets.lean                        Driver/Proofs/Audit.lean
        │                                            │
        ▼                                            ▼
    Main.lean (生成 C 代码)                     Driver.lean (证明总入口)
```

## 驱动开发路径

| 路径 | 职责 |
| --- | --- |
| [Driver/Hardware/](Driver/Hardware/) | 硬件侧交付寄存器地址、设备状态和 `MmioDevice` 读写事务。`read32` 同时返回读值和后继状态，可表示 FIFO 出队或读清零。 |
| [Driver/Subsystems/](Driver/Subsystems/) | 子系统侧定义操作、参数、返回值和可观察效果。GPIO 规约覆盖线路方向与电平，USB 规约覆盖 root hub 的端口状态与变化位。 |
| [Driver/Linux/](Driver/Linux/) | OS wrapper 处理 Linux ABI、参数转换和回调注册。`Model.lean` 描述 Lean 解释器使用的资源、锁和 MMIO 原语。`Usb.lean` 是 USB 主控制器回调契约和 wrapper 的入口。 |
| [Driver/Drivers/](Driver/Drivers/) · [Driver/Proofs/](Driver/Proofs/) | Agent 用 `Stmt` 编写寄存器操作，并证明回调在设备模型上满足子系统规约。这里也存放通用安全及编译等价定理。 |
| [Driver/Targets.lean](Driver/Targets.lean) · [Main.lean](Main.lean) | 组装设备参数、回调和 wrapper。证明和生成器从同一目标取得回调。 |
| [Driver/Core/](Driver/Core/) · [Driver/Backend/](Driver/Backend/) | 驱动 DSL、源解释器、C 子集 AST、lowering 和 C 打印。 |
| [generated/](generated/) · [tests/](tests/) | 生成的 Linux C、宿主差分测试与 QEMU 集成测试。 |

### 硬件模型交付

在 `Driver/Hardware/<Chip>.lean` 提供设备状态 `State`、复位状态或允许的初始状态、命名寄存器偏移，以及 `device : Driver.MmioDevice State`。驱动 agent 会用这些定义编写寄存器操作，并把设备模型和 Linux 子系统规约用于证明。 [MMIO 接口](Driver/Hardware/MMIO.lean)

- `read32` 接收映射窗口内的字节偏移，返回 32 位读值和后继状态。读清零和 FIFO 出队应体现在后继状态里。
- `write32` 接收字节偏移和 32 位写值，返回写入后的状态。写一清除、写掩码等行为应体现在状态更新里。
- 标明支持的访问范围和对齐要求。`none` 表示模型对该事务没有定义转移。

如果 Verilog→Lean 前端导出逐周期 `step`，保留生成的模块，再用设备模块把总线握手抽象成一次完成的 MMIO 事务。说明时钟、复位、外部输入和总线完成条件，以及两次事务之间允许的硬件推进。附上几组成对的 RTL 仿真和 Lean 轨迹，例如复位后的读取、一次带副作用的访问和一次非法或保留地址访问。

USB root hub 设备还需导出 `rootHub : Driver.Usb.RootHubModel State`，给出从 1 编号的端口、端口数、最小映射窗口和最大端口数。端口状态字的低 16 位是状态，高 16 位是变化位。PCI 设备再提供 PCI ID。 [RootHubModel](Driver/Subsystems/Usb.lean) · [OHCI 设备模型](Driver/Hardware/OHCI.lean)

当前示例使用手写事务模型。单端口测试设备在独立的确认寄存器接收变化位编号，OHCI 则在状态寄存器接收位掩码。两份模型导出同一类接口，可用下面的命令单独构建。 [单端口设备示例](Driver/Tests/UsbDevice.lean)

```sh
lake build +Driver.Hardware.OHCI +Driver.Tests.UsbDevice
```

### PL061 GPIO 示例

1. 交给 agent 的输入是 [PL061 寄存器模型](Driver/Hardware/PL061.lean)、[GPIO 行为规约](Driver/Subsystems/Gpio.lean)和 [gpiolib wrapper](Driver/Linux/Gpio.lean)。`GpioOp` 标识操作，`Satisfies` 定义返回值和调用后的线路状态。
2. 在 [PL061 回调](Driver/Drivers/PL061.lean)中为 `GpioOp` 填写 `Stmt`。第一个参数是线号，第二个参数（如有）由 wrapper 转成 `0` 或 `1`。wrapper 根据同一份操作列表连接 Lean 回调和 `gpio_chip` 字段。
3. 在 [PL061 证明](Driver/Proofs/PL061.lean)中验证 `Targets.gpio`。`callbackFunctionality` 证明每个 ABI 范围内的线号都有 `some` 执行结果且满足规约。非法线号返回 `-EINVAL`，没有 MMIO 事件。`loweredCallbackFunctionality` 将规约结论传到 C AST。
4. 用 `make check` 构建证明并检查生成 C 和宿主行为。增加目标时，在 [Targets](Driver/Targets.lean)中登记绑定，在 [Audit](Driver/Proofs/Audit.lean)中导入验收证明，并在 Make 输出列表和集成测试中登记产物。

`direction_output` 的规约观察回调返回时的方向和电平。要证明切换瞬间的电平，需要在硬件模型中暴露中间状态，并在规约中描述允许的信号变化。

### USB 主控制器的接入契约

添加 USB 主控制器时，向 agent 提供 [Driver/Linux/Usb.lean](Driver/Linux/Usb.lean) 和设备的 Lean 模型。

| 输入或交付物 | 内容 |
| --- | --- |
| [HCD 回调目录](Driver/Linux/Usb/Hcd.lean) | `HcdCallback.contract` 包含 Linux 7.1.8 的 43 个 `hc_driver` 函数指针。每项给出 C 参数和返回类型、调用上下文、要求的控制器能力及前后置义务。生成器据此发出 ABI 类型断言。 |
| [URB 生命周期](Driver/Linux/Usb/Transfer.lean) | `HcdLifecycleStep` 描述普通 URB 的提交、取消、DMA 退役、giveback 和释放。模型证明一次提交至多 giveback 一次，并约束控制器释放前的停止和排空顺序。设备实现需把实际 DMA 和停机行为对应到这些事件。 |
| [设备 Lean 模型](Driver/Subsystems/Usb.lean) | `RootHubModel` 给出 MMIO 事务、资源窗口、端口数及 USB 可见状态。PCI 设备再提供 PCI ID，标准 OHCI 设备还可指定时序 quirk。 |
| [Agent 的 Lean 驱动](Driver/Linux/Usb/RootHub.lean) | 提交 `RootHubDriver`，包括端口操作的 `Stmt` 和 `ValidRootPortBodies` 证明。共享模块提供参数检查、锁和 C AST 正确性定理。 |
| [PCI HCD wrapper](Driver/Linux/Usb/Pci.lean) | `emitPci` 使用已证明的回调、设备 ID 和控制器家族的原生引擎生成 C。注册前检查各回调的提供情况。相同引擎下的新设备可以复用此 wrapper。 |

这个入口覆盖 USB 主控制器的 `hc_driver` 角色。当前可生成的 Lean 回调覆盖 root hub 的端口状态读取和变化位确认，其他槽由原生引擎、usbcore 默认路径或能力配置提供。新增传输引擎需要实现调度及 DMA、IRQ 等原语，并证明其行为满足生命周期契约。USB 外设接口驱动和 gadget 使用各自的 Linux 回调表。

复用测试使用一个单端口模型。它有独立的状态和确认寄存器，确认时写入变化位选择器。Agent 从设备模型和 `Driver.Linux.Usb` 实现并证明了回调，宿主测试执行其生成的 C。 [设备输入](Driver/Tests/UsbDevice.lean) · [Agent 实现和证明](Driver/Tests/UsbReuse.lean)

### OHCI USB 示例

| 交付物 | 内容 |
| --- | --- |
| [OHCI 硬件模型](Driver/Hardware/OHCI.lean) | 从 `0x54` 开始的 32 位端口状态寄存器，端口从 1 编号。写一清除变化位。模型还给出 QEMU 的 PCI ID。 |
| [OHCI 原生引擎适配](Driver/Linux/OHCI.lean) | 提供原生回调的可用性、OHCI 锁、端口数和初始化。公共 PCI HCD wrapper 使用这些信息安装 Lean 实现并注册设备。 |
| [Lean 驱动](Driver/Drivers/OHCI.lean) · [证明](Driver/Proofs/OHCI.lean) | 合法请求恰好访问一个对齐且已映射的端口寄存器。确认变化只写目标掩码。非法请求在加锁和 MMIO 前返回 `-EPIPE`。证明和 C 生成使用同一份 `RootHubDriver`。 |

Linux 的 OHCI core 负责调度、DMA、IRQ、端口复位和其余 hub 请求。QEMU 在第三个端口连接外接 Hub，磁盘接在该 Hub 的第一个端口。Guest 通过 USBFS 检查空端口、占用端口和越界端口，并分别验证磁盘的设备描述符控制传输和块读的批量传输。PCI 解绑移除 root hub 和磁盘，重新绑定后重复检查。硬件模型覆盖每次调用中的端口寄存器效果，外设时序和原生 OHCI 传输层通过集成测试验收。 [Linux USB Host API](https://docs.kernel.org/driver-api/usb/usb.html) · [QEMU OHCI 寄存器实现](https://github.com/qemu/qemu/blob/master/hw/usb/hcd-ohci.c)

### USB 系统配置与规约

[USB 配置片段](drivers/usb/stack.config) 启用 Linux 7.1.8 的下列原生实现。Lean 模块提供可执行规约和经过公理审计的不变量。OHCI 的端口回调继续由 Lean 生成 C。

| Linux 目录 | 内核路径与 Lean 规约 |
| --- | --- |
| `drivers/usb/core/` | usbcore 与 Hub 枚举。[Core](Driver/Subsystems/Usb/Core.lean) 描述端口上电、连接、复位、地址分配、配置及变化位。 |
| `drivers/usb/host/` | OHCI、xHCI。现有 [HCD 契约](Driver/Linux/Usb/Hcd.lean) 和 [URB 生命周期](Driver/Linux/Usb/Transfer.lean) 描述提交、取消、DMA 退役及完成。 |
| `drivers/usb/gadget/` | libcomposite、configfs 和 mass-storage function。[Gadget](Driver/Subsystems/Usb/Gadget.lean) 描述 EP0 数据与状态阶段，以及地址和配置提交。 |
| `drivers/usb/gadget/udc/` | UDC core，QEMU `virt` 使用 dummy HCD/UDC 闭环。[Udc](Driver/Subsystems/Usb/Udc.lean) 描述端点队列、取消、完成和停机排空。 |
| `drivers/usb/storage/` | usb-storage/BOT、UAS 和 SCSI 块设备。[Storage](Driver/Subsystems/Usb/Storage.lean) 描述 SCSI READ/WRITE(10)、BOT 命令及状态包装、STALL 重试和复位恢复。 |
| `drivers/usb/dwc3/` | DWC3 dual-role core、xHCI 主机和 gadget 控制器。[Dwc3](Driver/Subsystems/Usb/Dwc3.lean) 组合端口策略、角色切换和移除条件。 |
| `drivers/usb/typec/` | Type-C class、TCPM 和 TCPCI。[TypeC](Driver/Subsystems/Usb/TypeC.lean) 描述连接代次、方向和彼此独立的数据与电源角色。 |
| `drivers/usb/roles/` | USB role-switch class。[Roles](Driver/Subsystems/Usb/Roles.lean) 描述控制器停机与启动的串行化、失败重试及过期完成处理。 |

可以把片段合并到现有板级配置。此命令先在临时文件上运行 `olddefconfig`，确认片段中的选项全部生效，再替换目标 `.config`。

```sh
make usb-config KERNEL_SRC=/path/to/linux-7.1.8 KERNEL_OUT=/path/to/kernel-build
```

实板配置取决于 SoC、PHY、TCPC 和板载设备树。Linux 使用设备树中的连接器关联，将 Type-C 协商结果交给 DWC3 角色切换。设备角色下，configfs 将功能绑定到 `/sys/class/udc/` 注册的控制器。 [Linux Type-C API](https://docs.kernel.org/driver-api/usb/typec.html) · [Linux gadget configfs 文档](https://docs.kernel.org/usb/gadget_configfs.html)

### NanoPC-T6 实板驱动

FriendlyElec NanoPC-T6 的 USB-C 数据口使用 FUSB302、Rockchip USB2/USBDP PHY 和 RK3588 DWC3。内核通过 FUSB302/TCPM 处理插拔、方向及 PD 协商，通过 USB role-switch 启动 xHCI 主机或 DWC3 UDC。板卡使用独立的 DC 12 V 电源。 [板卡手册](https://wiki.friendlyelec.com/wiki/index.php/NanoPC-T6)

使用干净的 Linux 7.1.8 源码树构建，所需工具为 ARM64 交叉 GCC、Linux 构建依赖和 `fdtget`。

~~~sh
make usb-nanopc-t6 KERNEL_SRC=/path/to/linux-7.1.8 JOBS=12
~~~

目标合并 [NanoPC-T6 配置](drivers/usb/boards/nanopc-t6.config)，构建 ARM64 `Image` 和原生 `rk3588-nanopc-t6.dtb`，检查内建 USB 组件以及 DTB 中 DWC3、FUSB302、VBUS 和 PHY 的连接。默认输出目录为 `build/usb-nanopc-t6/`，可通过 `KERNEL_OUT` 指定。板卡已有的启动方式负责加载 Image 和 DTB。启动所需的根文件系统、固件和其他内核模块按板卡系统配置提供。

板上验收使用 [hardware-test.sh](drivers/usb/hardware-test.sh)，需要 GNU coreutils 和 util-linux 的 `blockdev`。`port0` 是示例，请使用 `/sys/class/typec/` 中连接到该 DWC3 控制器的实际端口。脚本根据设备树端点、sysfs 设备和驱动绑定核对拓扑。运行 Gadget 用例前需在 `/sys/kernel/config` 挂载 configfs。

~~~sh
sh drivers/usb/hardware-test.sh status port0 fc000000.usb

# 主机角色：将 Hub 或 USB 磁盘接到板上的 USB-C 数据口。
sudo sh drivers/usb/hardware-test.sh host port0 fc000000.usb /dev/sdX

# 设备角色：将板上的 USB-C 数据口连到 Linux 主机。
# 在已挂载 configfs 的板上，以只读方式导出一个测试镜像。
image=$(mktemp /tmp/lean-usb-test.XXXXXX)
printf '%s\n' 'NanoPC-T6 DWC3 gadget data' > "$image"
truncate -s 1M "$image"
sudo sh drivers/usb/hardware-test.sh gadget port0 fc000000.usb fc000000.usb "$image"

# 在另一台 Linux 主机上，使用板端输出的 SERIAL、BYTES、SHA256。
sudo sh drivers/usb/hardware-test.sh peer /dev/sdX "$SERIAL" "$BYTES" "$SHA256"
~~~

主机用例核对磁盘属于该 DWC3 控制器，报告实际绑定的 BOT 或 UAS 驱动并读取一个扇区。设备用例等待 DWC3 UDC 进入 `configured`，对端核对镜像的序列号、容量和 SHA-256。拔线或退出会清理本次 Gadget。拔线后 Type-C partner 应消失，DWC3 可能回到默认设备模式。

### QEMU 双角色回归设备

虚拟设备 `lean-usb-typec` 用同一个 Type-C 端口驱动两条数据路径。设备角色通过 UDC 的 VBUS 事件启用 configfs 存储 Gadget。主机角色断开该 Gadget，再启用 Versal DWC3 和 xHCI，枚举外接 Hub 和磁盘。测试检查断开和解绑时撤销相应的数据路径，并在重新枚举后读取切换前写入的扇区。 [内核夹具](tests/qemu/usb-typec-fixture.c) · [Guest 用例](tests/qemu/usb-system.c)

[Lean 设备模型](Driver/Hardware/UsbValidation.lean) 让同一个虚拟连接运行 Hub 枚举、Gadget EP0、UDC 请求、HCD 完成和 BOT 事务。[端到端回归](Driver/Tests/UsbValidation.lean) 检查两种角色、切换前排空、失败后的重试，以及拒绝旧连接代次和请求完成。`make check` 构建这些规约并运行回归。

## 构建和验证

需要 Lean 4.19.0、Lake、GNU Make 4.3 或更新版本，以及支持 UBSan 的宿主 C 编译器。使用 Elan 时，`lean-toolchain` 会选择对应工具链。[Lean 4.19.0 发布页](https://github.com/leanprover/lean4/releases/tag/v4.19.0)

```sh
make proof
make generate
make check
```

- `make proof` 通过 Lean 内核构建证明，并汇总依赖的公理。审计拒绝项目公理和预先列明的 Lean 基础公理之外的依赖，构建将 `sorry` 警告视为错误。
- `make generate` 构建并运行原生 Lean 生成器，把六份 C 源码更新到 `generated/`。
- `make check` 复核证明，逐字节比较重生成的 C 和 `generated/`，用 UBSan 编译 C 并执行 32 个宿主差分用例。预期返回值和 MMIO、锁轨迹由 Lean 源解释器计算。用例覆盖算术边界、GPIO 线号、UART/SPI 轮询，以及 USB 端口、变化位选择器和设备复用。

QEMU 测试需要一个可写的临时 Linux 7.1.8 源码树、ARM64 交叉 GCC 和静态 libc、Linux 构建依赖、支持 `virt` 和 `xlnx-versal-virt` 的 `qemu-system-aarch64`、`fdtget` 和 `fdtput`。

```sh
make qemu KERNEL_SRC=/tmp/linux-7.1.8 JOBS=8
```

脚本在临时源码树中安装生成的驱动、测试驱动和 Kbuild 规则，构建并检查内建 USB 组件，然后用同一个内核在两种机型上运行测试。

- `virt` 验证生成的 OHCI HCD、外接 Hub 枚举、读盘和 PCI 重绑定。虚拟 Type-C 设备通过 dummy HCD/UDC 验证 Gadget 枚举、读写、断开、重连及解绑。
- `xlnx-versal-virt` 对同一个验证设备分别运行 BOT 与 UAS 用例。主机角色使用原生 DWC3/xHCI，检查 USB 2/3 根 Hub、外接 Hub 后的 BOT 磁盘、直连的 SuperSpeed UAS 磁盘和切换后数据持久性。测试适配驱动匹配 QEMU 的初始主机状态及 xHCI 事件环寄存器写入顺序。设备角色使用 dummy UDC，DWC3 设备端寄存器行为与物理 Type-C/PD 信号仍需实板验证。 [QEMU DWC3 模型](https://github.com/qemu/qemu/blob/master/hw/usb/hcd-dwc3.c) · [QEMU xHCI 事件环实现](https://github.com/qemu/qemu/blob/master/hw/usb/hcd-xhci.c)

默认内核输出为 `build/qemu/`，可用 `KERNEL_OUT` 指定。串口日志在输出目录的 `lean-driver-test/` 下，文件名为 `serial.log`、`dwc3-serial.log` 和 `dwc3-uas-serial.log`。Lake 产物在 `.lake/`，生成副本和宿主测试夹具在 `build/rendered/`。`make clean` 清理 `.lake/` 与 `build/`。

## 语义与证明边界

指令语言支持局部变量、寄存器读写、条件分支、有界循环 `Stmt.repeatN` 和提前返回 errno。普通加、减、乘按模 2³² 截断。`Stmt.checked` 在结果越界时提前返回指定 errno。对于 checked 加法和乘法，C 后端用 `u64` 计算并检查结果。减法用大小比较检查下溢。移位计数达到 32 时结果为零，生成的条件表达式只在计数合法时执行 C 移位。生成 C 中的比较结果显式转换为 `u32`。

通用等价定理适用于任意硬件模型、输入和初始状态。语句定理比较返回控制流、局部变量、硬件与资源状态及事件历史。回调定理还比较锁与 MMIO 轨迹。probe/remove 定理比较 Linux 原语契约下的结果与回收顺序。

```lean
cRun dev (lower code) state locals = run dev code state locals
cCall dev (lowerCallback cb) args state = runCallback dev cb args state
```

等价定理的终点是 C 子集 AST。C 文本打印、插件中的 Linux ABI 适配、GCC 和 Linux 原语实现属于信任边界。宿主差分测试覆盖编译后的 C，Kbuild 和 QEMU 测试覆盖内核绑定。模型按单设备顺序派发，Linux 并发调度、驱动 core 的内部行为及寄存器以外的外设时序依赖各自的原语或环境契约。

## 设备原型

| 设备 | 模型和验证 |
| --- | --- |
| [GPIO](Driver/Drivers/PL061.lean) | PL061 的五个回调。证明逐位功能、地址边界、非法线号和锁配对。Guest 通过 GPIO v2 UAPI 验证八条线、资源检查、MMIO 占用、gpiolib 注册失败和重新绑定。 |
| [WDT](Driver/Drivers/Wdt.lean) | SBSA 控制帧的 start、stop、ping 和 set_timeout。证明乘法溢出时跳过 MMIO。Guest 通过 `/dev/watchdog0` 验证操作。 |
| [RTC](Driver/Drivers/Rtc.lean) | PL031 的 32 位秒数读写。证明两次回调之间没有时间推进时的读写往返。Guest 通过 `/dev/rtc0` 设定和读回日期。 |
| [UART](Driver/Drivers/Uart.lean) | 连接 Linux serial_core 的第二个 PL011。Lean 证明读取移除一个 RX 字节及 TX 满时有界超时。Guest 通过 `/dev/ttyLEAN0` 验证固定 115200、8N1 的内部回环。 |
| [SPI](Driver/Drivers/Spi.lean) | 连接 Linux SPI core 的八位单片选轮询控制器。Lean 用例覆盖最后一次轮询完成和超时。Guest 通过 `spi_sync_transfer` 在 ivshmem MMIO 上验证回环和 `-ETIMEDOUT`。 |
| [USB](Driver/Drivers/OHCI.lean) | PCI OHCI root hub 的端口状态读取和变化位确认。Guest 验证 USB 枚举、控制与 bulk 传输及重新绑定。 |

涉及 IRQ、DMA 或异步取消时，规约还需描述并发交错、请求完成和缓冲区所有权。验收应覆盖完成、超时和移除相遇的路径，包括请求至多完成一次，以及设备停止访问后才解除映射。进展性质需写明设备响应和调度假设。
