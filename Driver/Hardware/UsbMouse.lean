import Driver.Subsystems.Usb.Interrupt

namespace Driver.Hardware.UsbMouse

/-- HID boot mouse. The class SET_PROTOCOL request selects the fixed
three-byte prefix. Extra report bytes are ignored. -/
def stream : Usb.InterruptStream where
  id := { interfaceClass := 3, interfaceSubClass := 1, interfaceProtocol := 2 }
  endpoint := { minPacketBytes := ⟨3, by decide⟩ }
  capacity := ⟨8, by decide⟩
  setup := [Usb.Interface.ControlRequest.interfaceOutNoData .classSpecific 0x0b 0 ⟨1000, by decide⟩]

def expected (b : ByteView 3) : List Input.Event :=
  [.key .left ((b 0).toNat.testBit 0), .key .right ((b 0).toNat.testBit 1),
   .key .middle ((b 0).toNat.testBit 2), .relative .x (Input.signedByte (b 1).toNat),
   .relative .y (Input.signedByte (b 2).toNat), .sync]

def spec : Usb.InputDevice := ⟨stream, expected⟩

end Driver.Hardware.UsbMouse
