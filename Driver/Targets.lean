import Driver.Drivers.PL061
import Driver.Drivers.Rtc
import Driver.Drivers.Spi
import Driver.Drivers.Uart
import Driver.Drivers.Wdt
import Driver.Linux.Gpio
import Driver.Linux.OHCI
import Driver.Linux.Rtc
import Driver.Linux.Spi
import Driver.Linux.Uart
import Driver.Linux.Wdt
import Driver.Proofs.OHCI

namespace Driver.Targets

open Hardware

def gpio : Binding :=
  Linux.Gpio.binding "pl061-gpio" "lean-demo,pl061-gpio" "Lean PL061 GPIO"
    PL061.requiredBytes PL061.lineCount Gpio.pl061Body

def rtc : Binding := Linux.Rtc.binding PL031.aperture Rtc.rtcRead Rtc.rtcSet

def spi : Binding := Linux.Spi.binding PollingSPI.aperture Spi.spiByte

def uart : Binding :=
  Linux.Uart.binding PL011.aperture Uart.uartTx Uart.uartRx Uart.uartEmpty Uart.uartStart Uart.uartStop

def wdt : Binding := Linux.Wdt.binding SBSA.aperture Wdt.wdtStart Wdt.wdtStop Wdt.wdtPing Wdt.wdtTimeout

def usb (op : Usb.RootPortOp) : Callback := Ohci.driver.callback op

def bindings : List (String × Binding) :=
  [("pl061_gpio.c", gpio), ("sbsa_wdt.c", wdt), ("pl031_rtc.c", rtc),
   ("pl011_uart.c", uart), ("poll_spi.c", spi)]

def sources : List (String × String) :=
  (bindings.map fun (name, binding) => (name, emitPlatform binding)) ++
    [("ohci_usb.c", Linux.Ohci.emit OHCI.qemuPci "ohci-usb" "Lean OHCI USB controller" Ohci.driver)]

end Driver.Targets
