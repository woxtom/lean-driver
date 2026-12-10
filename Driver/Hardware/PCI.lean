namespace Driver.Hardware

/-- Numeric PCI identity used to match a device and its subsystem. -/
structure PciId where
  vendor : UInt16
  device : UInt16
  subvendor : UInt16
  subdevice : UInt16
  classCode : BitVec 24

end Driver.Hardware
