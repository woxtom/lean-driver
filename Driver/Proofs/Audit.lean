import Driver.Tests.UsbChannel
import Driver.Tests.UsbHidKeys
import Driver.Tests.UsbEcm
import Driver.Tests.UsbInput
import Driver.Tests.UsbCommands
import Driver.Tests.UsbSerial
import Driver.Tests.UsbStreamLifecycle
import Driver.Agent.Usb.Audit
import Driver.Proofs.AsyncRequest
import Driver.Proofs.Edu
import Driver.Proofs.OHCI
import Driver.Proofs.PL061
import Driver.Proofs.Rtc
import Driver.Proofs.Safety
import Driver.Proofs.Spi
import Driver.Proofs.Uart
import Driver.Proofs.Wdt
import Driver.Subsystems.Usb.Dwc3
import Driver.Subsystems.Usb.Storage
import Driver.Tests.CoreCases
import Driver.Tests.UsbLifecycle
import Driver.Tests.UsbValidation

open Lean Elab Command in
run_cmd do
  Driver.Usb.checkCatalog
  let env ← getEnv
  let modules := env.allImportedModuleNames
  let allowed := Driver.Proofs.allowedAxioms
  let mut used := #[]
  let mut checked := 0
  -- Structure fields may carry proofs inside ordinary definitions.
  for root in #[``Driver.Targets.sources, ``Driver.Tests.DmaReuse.binding, ``Driver.Tests.UsbInput.fixture,
      ``Driver.Tests.UsbChannel.cases, ``Driver.Tests.UsbHidKeys.cases, ``Driver.Tests.UsbEcm.cases, ``Driver.Tests.UsbSerial.cases,
      ``Driver.Tests.UsbCommands.descriptorFixture, ``Driver.Tests.UsbCommands.bulkFixture] do
    Driver.Proofs.checkBinding root
  for (name, info) in env.constants do
    let some index := env.getModuleIdxFor? name | continue
    unless Name.isPrefixOf `Driver modules[index.toNat]! do continue
    match info with
    | .axiomInfo _ =>
      unless (privateToUserName name).isInternal do
        throwError "Unexpected project axiom {name}"
    | .thmInfo _ =>
      for axiomName in ← collectAxioms name do
        unless allowed.contains axiomName do
          throwError "Theorem {name} depends on unexpected axiom {axiomName}"
        unless used.contains axiomName do
          used := used.push axiomName
      checked := checked + 1
    | _ => pure ()
  logInfo m!"Checked {checked} Lean theorems using axioms {used}"
