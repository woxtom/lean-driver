import Driver.Hardware.UsbMouse

namespace Driver.UsbMouse

def fields : List (Input.Field 3) :=
  [.key .left 0 0, .key .right 0 1, .key .middle 0 2,
   .relative .x 1, .relative .y 2]

end Driver.UsbMouse
