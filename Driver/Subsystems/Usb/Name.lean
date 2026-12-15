import Std

namespace Driver.Usb

/-- A single driver identifier usable in a USB driver name, sysfs component,
C string literal and Kbuild basename. Keep room for kernel module metadata. -/
def validDriverName (name : String) : Bool :=
  match name.toList with
  | [] => false
  | c :: rest =>
    c.isLower && name.length ≤ 48 &&
    rest.all fun d => d.isLower || d.isDigit || d == '-' || d == '_'

abbrev DriverName := { s : String // validDriverName s = true }

end Driver.Usb
