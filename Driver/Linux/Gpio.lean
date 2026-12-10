import Driver.Linux.Platform
import Driver.Subsystems.Gpio

namespace Driver.Linux.Gpio

open Driver.Gpio

private def fieldName : GpioOp → String
  | .getDirection => "get_direction"
  | .directionInput => "direction_input"
  | .directionOutput => "direction_output"
  | .get => "get"
  | .setLevel => "set"

private def coreName (op : GpioOp) : String := fieldName op ++ "_core"

/-- Validate the offset before the common callback wrapper takes the MMIO lock. -/
def callback (lineCount : Nat) (op : GpioOp) (body : Stmt) : Callback :=
  ⟨op.argc, some (.bin .less (.var 0) (.imm lineCount), .invalid), body⟩

private def abiDefinition (op : GpioOp) : String :=
  let parameter := if op.argc == 2 then ", int value" else ""
  let argument := if op.argc == 2 then ", !!value" else ""
  lines [s!"static int lean_{fieldName op}(struct gpio_chip *gc, unsigned int offset{parameter})",
    "{", tab ++ s!"return {coreName op}(gpiochip_get_data(gc), offset{argument});", "}", ""]

def binding (driverName compatible description : String) (mmioBytes lineCount : Nat)
    (body : GpioOp → Stmt) : Binding where
  driverName := driverName
  compatible := compatible
  description := description
  mmioBytes := mmioBytes
  callbacks := GpioOp.all.map fun op => ⟨coreName op, callback lineCount op (body op)⟩
  extraHeaders := ["linux/gpio/driver.h"]
  extraMembers := ["struct gpio_chip chip;"]
  abiDefinitions := String.join (GpioOp.all.map abiDefinition)
  registration :=
    [s!"d->chip.label = {quoted driverName};",
     "d->chip.parent = dev;",
     "d->chip.owner = THIS_MODULE;",
     "d->chip.base = -1;",
     s!"d->chip.ngpio = {lineCount};"] ++
    GpioOp.all.map (fun op => s!"d->chip.{fieldName op} = lean_{fieldName op};") ++
    ["return devm_gpiochip_add_data(dev, &d->chip, d);"]

end Driver.Linux.Gpio
