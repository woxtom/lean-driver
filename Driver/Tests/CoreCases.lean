import Driver.Tests.DmaReuse
import Driver.Targets
import Driver.Tests.UsbReuse

namespace Driver.Tests

def pureCode (args : Nat) (code : Stmt) : Callback := ⟨args, none, code⟩

def wrapCode : Callback := pureCode 2
  (.assign 2 (.bin (.arithmetic .add) (.var 0) (.var 1)) ;;
   .assign 3 (.bin (.arithmetic .multiply) (.var 0) (.var 1)) ;;
   .store (.imm 0) (.bin (.arithmetic .subtract) (.var 2) (.var 3)) ;;
   .ret (.bin (.arithmetic .subtract) (.imm 0) (.var 1)))

def shiftsCode : Callback := pureCode 2
  (.store (.imm 0) (.bin .shiftL (.var 0) (.var 1)) ;;
   .ret (.bin .shiftR (.var 0) (.var 1)))

def checkedCode : Callback := pureCode 3
  (.checked 3 .add (.var 0) (.var 1) .range ;;
   .checked 4 .subtract (.var 3) (.var 2) .invalid ;;
   .ret (.var 4))

def promotedCode : Callback := pureCode 2
  (.store (.imm 0) (.bin .shiftL (.bin .less (.var 0) (.var 1)) (.imm 31)) ;;
   .ret (.complement (.bin .equal (.var 0) (.var 1))))

structure TestCase where
  name : String
  arguments : List Nat
  reads : List Nat

def suites : List (String × Callback × List TestCase) :=
  [("wrap_core", wrapCode, [⟨"unsigned wrap", [max32, 3], []⟩]),
   ("shifts_core", shiftsCode,
     [⟨"shift 31", [max32, 31], []⟩, ⟨"shift 32", [max32, 32], []⟩,
      ⟨"shift UINT_MAX", [max32, max32], []⟩]),
   ("checked_core", checkedCode,
     [⟨"checked arithmetic", [10, 5, 3], []⟩, ⟨"checked add overflow", [max32, 1, 0], []⟩,
      ⟨"checked subtract underflow", [3, 5, 9], []⟩]),
   ("promoted_core", promotedCode,
     [⟨"comparison promotes to u32 before shifting", [0, 1], []⟩,
      ⟨"comparison complement remains u32 on return", [1, 1], []⟩]),
   ("wdt_core", Targets.wdt.callbacks[Wdt.WdtOp.setTimeout.index].implementation,
     [⟨"watchdog timeout overflow", [max32, 2], []⟩,
      ⟨"watchdog maximum timeout product", [max32, 1], []⟩,
      ⟨"watchdog zero timeout", [0, 1], []⟩]),
   ("rtc_core", Targets.rtc.callbacks[Rtc.RtcOp.readTime.index].implementation,
     [⟨"RTC unsigned maximum", [], [max32]⟩]),
   ("uart_transmit", Targets.uart.callbacks[Uart.UartOp.transmit.index].implementation,
     [⟨"UART becomes ready", [65], [32, 32, 0]⟩,
      ⟨"UART transmit timeout", [65], List.replicate 16 32⟩]),
   ("uart_receive", Targets.uart.callbacks[Uart.UartOp.receive.index].implementation,
     [⟨"UART empty RX", [], [16]⟩, ⟨"UART byte mask", [], [0, 1345]⟩]),
   ("spi_core", Targets.spi.callbacks[Spi.SpiOp.transferByte.index].implementation,
     [⟨"SPI ready on last poll", [165], List.replicate 15 0 ++ [1, 165]⟩,
      ⟨"SPI timeout", [165], List.replicate 16 0⟩]),
   ("gpio_guard", Targets.gpio.callbacks[Gpio.GpioOp.getDirection.index].implementation,
     [⟨"GPIO invalid shift rejected", [max32], []⟩, ⟨"GPIO reads bit seven", [7], [128]⟩]),
   ("usb_port_status", Targets.usb .getStatus,
     [⟨"USB first port status", [1, 3], [0x00010303]⟩,
      ⟨"USB last port preserves unsigned status", [15, 15], [max32]⟩,
      ⟨"USB port zero stalls", [0, 3], []⟩,
      ⟨"USB missing port stalls", [4, 3], []⟩]),
   ("usb_ack_change", Targets.usb .acknowledgeChange,
     [⟨"USB clears connection change with one write", [2, 3, 16], []⟩,
      ⟨"USB clears reset change on the last port", [15, 15, 20], []⟩,
      ⟨"USB change on a missing port stalls", [4, 3, 16], []⟩,
      ⟨"USB non-change feature stalls", [1, 3, 15], []⟩,
      ⟨"USB unsupported change feature stalls", [1, 3, 21], []⟩]),
   ("usb_device_status", UsbReuse.driver.callback .getStatus,
     [⟨"USB test controller reads its status register", [1, 1], [0x00010303]⟩]),
   ("usb_device_ack", UsbReuse.driver.callback .acknowledgeChange,
     [⟨"USB test controller writes the selector to its acknowledge register", [1, 1, 20], []⟩])]

def dmaSuites : List (String × Callback × List (TestCase × DmaSlot)) :=
  let edu := Linux.Edu.binding.driver.program.callback
  let fixture := DmaReuse.binding.driver.program.callback
  [("fixture_send", fixture (.submit false), [
    (⟨"fixture TX doorbell", [4096, 3], []⟩, {})]),
   ("fixture_receive", fixture (.submit true), [
    (⟨"fixture RX doorbell", [8192, 42], []⟩, {})]),
   ("fixture_irq", fixture .irq, [
    (⟨"fixture shared status", [], [2]⟩, ⟨.device, 42⟩),
    (⟨"fixture running", [], [1]⟩, ⟨.device, 42⟩)]),
   ("fixture_busy", fixture .busy, [
    (⟨"fixture idle", [], [0]⟩, {})]),
   ("busy_core", edu .busy, [
    (⟨"EDU RUN set", [], [7]⟩, ⟨.device, 0⟩),
    (⟨"EDU RUN cleared", [], [6]⟩, ⟨.device, 42⟩)]),
   ("send_core", edu (.submit false), [
    (⟨"publish before doorbell", [4096, max32], []⟩, {}),
    (⟨"reject racing sender", [4096, 0], []⟩, ⟨.device, 42⟩)]),
   ("receive_core", edu (.submit true), [
    (⟨"receive reverses endpoints", [4096, 0], []⟩, {}),
    (⟨"protect uncollected data", [4096, 0], []⟩, ⟨.done, 42⟩)]),
   ("irq_core", edu .irq, [
    (⟨"unrelated shared IRQ", [], [1]⟩, ⟨.device, 42⟩),
    (⟨"still running", [], [256, 7]⟩, ⟨.device, 42⟩),
    (⟨"ack DMA only", [], [257, 6]⟩, ⟨.device, 42⟩),
    (⟨"duplicate IRQ cannot wake twice", [], [256, 4]⟩, ⟨.done, 42⟩)]),
   ("collect_core", edu .collect, [
    (⟨"early read", [], []⟩, ⟨.device, 42⟩),
    (⟨"read after barrier", [], []⟩, ⟨.done, max32⟩),
    (⟨"duplicate read", [], []⟩, ⟨.cpu, 42⟩)])]

def ownerName : DmaOwner → String
  | .cpu => "SLOT_CPU"
  | .device => "SLOT_DEVICE"
  | .done => "SLOT_DONE"

def scriptedReads : MmioDevice (List Nat) where
  read32 stream _ := match stream with
    | [] => none
    | v :: rest => some (v, rest)
  write32 stream _ _ := some stream

def printEvent : Event → String
  | .dmaWrite v => "{ DMA_WRITE, 0, " ++ wordLiteral v ++ " }"
  | .dmaRead v => "{ DMA_READ, 0, " ++ wordLiteral v ++ " }"
  | .dmaWmb => "{ DMA_WMB, 0, 0 }"
  | .dmaRmb => "{ DMA_RMB, 0, 0 }"
  | .lock => "{ TAKE, 0, 0 }"
  | .unlock => "{ DROP, 0, 0 }"
  | .readl offset => "{ READ, " ++ wordLiteral offset ++ ", 0 }"
  | .writel offset value => "{ WRITE, " ++ wordLiteral offset ++ ", " ++ wordLiteral value ++ " }"

def printCase (symbol : String) (cb : Callback) (tc : TestCase) (dma : DmaSlot := {}) : String :=
  let inputs := tc.reads
  let args := tc.arguments
  match runCallback scriptedReads cb args { live [] inputs 4096 with dma } with
  | none => line "#error Lean test case produced a model fault"
  | some x =>
    let history := ", ".intercalate (x.events.map printEvent)
    let words := ", ".intercalate ((inputs ++ [0]).map wordLiteral)
    let params := String.join (args.map fun v => ", " ++ wordLiteral v)
    let indent := tab ++ tab
    indented "{" ++
    cLine indent ("const uint32_t input[] = { " ++ words ++ " };") ++
    cLine indent ("const struct event expected[] = { " ++ history ++ " };") ++
    line "" ++ cLine indent s!"begin({quoted tc.name}, input, {inputs.length});" ++
    cLine indent s!"device.owner = {ownerName dma.owner};" ++
    cLine indent s!"*device.word = {wordLiteral dma.word};" ++
    cLine indent s!"verify({symbol}(&device{params}), {x.result}LL, expected, ARRAY_SIZE(expected));" ++
    cLine indent s!"require(device.owner == {ownerName x.after.dma.owner} && *device.word == {wordLiteral x.after.dma.word}, {quoted "DMA state differs from Lean"});" ++
    indented "}"

def coreCases : String :=
  String.join (suites.map fun (name, fn, _) => emitCore name fn) ++
  String.join (dmaSuites.map fun (name, fn, _) => emitCore name fn) ++
  lines ["static void run_cases(void)", "{"] ++
  String.join (suites.map fun (name, fn, cases) => String.join (cases.map fun tc => printCase name fn tc)) ++
  String.join (dmaSuites.map fun (name, fn, cases) =>
    String.join (cases.map fun (tc, dma) => printCase name fn tc dma)) ++
  line "}"

end Driver.Tests
