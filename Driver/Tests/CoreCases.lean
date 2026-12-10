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
   ("wdt_core", Wdt.wdtTimeout,
     [⟨"watchdog timeout overflow", [max32, 2], []⟩,
      ⟨"watchdog maximum timeout product", [max32, 1], []⟩,
      ⟨"watchdog zero timeout", [0, 1], []⟩]),
   ("rtc_core", Rtc.rtcRead, [⟨"RTC unsigned maximum", [], [max32]⟩]),
   ("uart_transmit", Uart.uartTx,
     [⟨"UART becomes ready", [65], [32, 32, 0]⟩,
      ⟨"UART transmit timeout", [65], List.replicate 16 32⟩]),
   ("uart_receive", Uart.uartRx,
     [⟨"UART empty RX", [], [16]⟩, ⟨"UART byte mask", [], [0, 1345]⟩]),
   ("spi_core", Spi.spiByte,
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

def scriptedReads : MmioDevice (List Nat) where
  read32 stream _ := match stream with
    | [] => none
    | v :: rest => some (v, rest)
  write32 stream _ _ := some stream

def printEvent : Event → String
  | .lock => "{ TAKE, 0, 0 }"
  | .unlock => "{ DROP, 0, 0 }"
  | .readl offset => "{ READ, " ++ wordLiteral offset ++ ", 0 }"
  | .writel offset value => "{ WRITE, " ++ wordLiteral offset ++ ", " ++ wordLiteral value ++ " }"

def printCase (symbol : String) (cb : Callback) (tc : TestCase) : String :=
  let inputs := tc.reads
  let args := tc.arguments
  match runCallback scriptedReads cb args (live [] inputs 4096) with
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
    cLine indent s!"verify({symbol}(&device{params}), {x.result}LL, expected, ARRAY_SIZE(expected));" ++
    indented "}"

def coreCases : String :=
  String.join (suites.map fun (name, fn, _) => emitCore name fn) ++
  lines ["static void run_cases(void)", "{"] ++
  String.join (suites.map fun (name, fn, cases) => String.join (cases.map (printCase name fn))) ++
  line "}"

end Driver.Tests
