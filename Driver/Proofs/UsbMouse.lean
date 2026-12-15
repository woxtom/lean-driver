import Driver.Drivers.UsbMouse
import Driver.Proofs.UsbInput

namespace Driver.UsbMouse

open Hardware.UsbMouse

def driver : Usb.InputDriver spec where
  fields := fields
  correct := by intro bytes; rfl

theorem loweredReport (bytes : ByteView 3) :
    (fields.mapM (Input.loweredEvent bytes)).map (· ++ [.sync]) = some (expected bytes) :=
  Input.loweredFrame driver bytes

theorem invalidReport (status : Int) (bytes : List UInt8)
    (bad : status ≠ 0 ∨ bytes.length < 3 ∨ 8 < bytes.length) :
    Usb.InputDriver.events (d := spec) driver status bytes = [] :=
  Usb.InputDriver.reject (d := spec) driver status bytes bad

end Driver.UsbMouse
