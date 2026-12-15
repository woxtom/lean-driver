import Driver.Subsystems.Input
import Driver.Backend.EmitC

namespace Driver.Linux.Input

open Driver.Input

def keyName : Key → String
  | .left => "BTN_LEFT"
  | .right => "BTN_RIGHT"
  | .middle => "BTN_MIDDLE"
  | .side => "BTN_SIDE"
  | .extra => "BTN_EXTRA"
  | .volumeUp => "KEY_VOLUMEUP"
  | .volumeDown => "KEY_VOLUMEDOWN"

def axisName : Axis → String
  | .x => "REL_X"
  | .y => "REL_Y"
  | .wheel => "REL_WHEEL"

def absoluteName : AbsoluteAxis → String
  | .x => "ABS_X"
  | .y => "ABS_Y"
  | .pressure => "ABS_PRESSURE"

def capability : Field n → String
  | .key code _ _ => indented ("input_set_capability(input, EV_KEY, " ++ keyName code ++ ");")
  | .relative axis _ => indented ("input_set_capability(input, EV_REL, " ++ axisName axis ++ ");")
  | .absolute16 axis _ _ limit =>
    indented s!"input_set_abs_params(input, {absoluteName axis}, 0, {limit.val}, 0, 0);"

private def reportField (f : Field n) : String :=
  let value := printExpr (lowerExpr f.expr)
  match f with
  | .key code _ _ => indented ("input_report_key(input, " ++ keyName code ++ ", " ++ value ++ ");")
  | .relative axis _ =>
    indented ("input_report_rel(input, " ++ axisName axis ++ ", " ++
      value ++ " < 128 ? (int)" ++ value ++ " : (int)" ++ value ++ " - 256);")
  | .absolute16 axis _ _ limit =>
    indented s!"input_report_abs(input, {absoluteName axis}, min_t(u32, {value}, {limit.val}));"

/-- Bytes come from the completed transfer, never a device-owned buffer.
Only materialize locals referenced by the bounded field list. -/
def emitReport (decoder : Decoder n expected) : String :=
  let slots := (decoder.fields.flatMap (fun f => exprSlots (lowerExpr f.expr))).eraseDups
  lines ["static void lean_report(void *context, const u8 *data, unsigned int length)", "{"] ++
  indented "struct input_dev *input = context;" ++
  indented ("if (length < " ++ wordLiteral n ++ ")") ++
  cLine (tab ++ tab) "return;" ++
  String.join (slots.map fun i => indented s!"const u32 {varName i} = data[{i}];") ++
  String.join (decoder.fields.map reportField) ++
  indented "input_sync(input);" ++ lines ["}", ""]

end Driver.Linux.Input
