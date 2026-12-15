import Driver.Linux.Usb.Input
import Driver.Linux.Usb.Hcd
import Driver.Linux.Usb.Transfer
import Driver.Linux.Usb.RootHub
import Driver.Linux.Usb.Pci

/-!
# Linux USB interface drivers and host controllers

`emitInput` combines a certified bounded decoder with USB interrupt-IN and
Linux input glue. `Interface` supplies setup and synchronous transfer helpers.

`HcdCallback.contract` documents the Linux HCD slots and their call obligations.
`HcdLifecycleTrace` specifies non-root-hub URB ownership and controller teardown.
A device supplies a `Driver.Usb.RootHubModel`. An agent implements the root-port
bodies and proves `ValidRootPortBodies` to construct a `RootHubDriver`.
`emitPci` combines that program with the device identity and a native engine.
-/
