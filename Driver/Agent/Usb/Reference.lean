import Driver.Agent.Usb
import Lean.Elab.Term
import Lean.PrettyPrinter

namespace Driver.Usb

open Lean Lean.PrettyPrinter Lean.PrettyPrinter.Delaborator

/-- Quote the compiled types so the offline reference tracks the authoring API. -/
local elab "usbSignatures%" "[" declarations:ident,* "]" : term => do
  let entries ← declarations.getElems.mapM fun declaration => do
    let name ← Elab.realizeGlobalConstNoOverloadWithInfo declaration
    let info ← getConstInfo name
    let signature ← withOptions (pp.fullNames.set · true) do
      let constant := mkConst name (info.levelParams.map mkLevelParam)
      let (stx, _) ← delabCore constant {} (delabConstWithSignature false)
      let `(declSigWithId| $_:ident $binders* : $result) := stx
        | throwErrorAt declaration "Could not format the signature of {name}"
      let type ← if binders.isEmpty then pure result else `(∀ $binders*, $result)
      ppTerm type
    return (name.toString, signature.pretty 100)
  return toExpr entries

private def commonReference : Array (String × String) :=
  usbSignatures% [DeviceSpec.mk, VerifiedDriver, idx, byte, word]

private def profileReference : Profile → Array (String × String)
  | .interruptInput => usbSignatures% [
      Profile.interruptInput, InputDevice.mk, InterruptStream.mk, InterruptStream.setupSafe,
      InterruptStream.width, Interface.Match.mk, Interface.ClassCode.mk, Interface.DeviceId.mk,
      Interface.InterruptIn.mk, Interface.ControlRequest.interfaceOutNoData,
      Input.Event.key, Input.Event.relative, Input.Event.absolute, Input.Event.sync,
      Input.Field.key, Input.Field.relative, Input.Field.absolute16,
      Input.signedByte, Input.frame, InputDriver, Input.Decoder.mk, Input.Decoder.correct,
      Input.Field.compatibleAbsoluteMaximum, Input.Decoder.absoluteMaximumConsistent,
      InputDriver.events]
  | .commands => usbSignatures% [
      Profile.commands, Commands.Device.mk, Interface.Match.mk, Interface.ClassCode.mk,
      Interface.DeviceId.mk, Commands.Submission.control, Commands.Submission.bulk,
      Commands.Submission.interrupt, Interface.Endpoint.mk, Commands.Profile.preflight,
      Commands.Profile.consistentEndpoints, Commands.CommandDriver.compatible,
      Interface.ControlIndex.fixed, Interface.ControlIndex.interfaceNumber,
      Commands.Profile.mk, Commands.Profile.trace, Commands.Output.control, Commands.Output.bulk,
      Commands.Output.interrupt, Commands.Input.control, Commands.Input.bulk,
      Commands.Input.interrupt, Commands.InterruptEndpoint.mk, Commands.InterruptEndpoint.accepts,
      Commands.ControlSetup.mk,
      Commands.ControlTarget.device, Commands.ControlTarget.interface,
      Commands.ControlTarget.interfaceClass, Commands.ControlTarget.interfaceVendor,
      Commands.BulkEndpoint.mk, Commands.ByteCheck.mk, Commands.ByteCheck.accepts,
      Commands.checksPass, Commands.sample, Commands.CommandDriver.mk,
      Commands.CommandDriver.traceCorrect, Commands.CommandDriver.responseCorrect,
      Commands.CommandDriver.feasible, Commands.CommandDriver.satisfiable]
  | .channel => usbSignatures% [
      Profile.channel, Channel.Device.mk, Bulk.Pair.mk, Bulk.Match.mk, Interface.ClassCode.mk,
      Interface.DeviceId.mk, Bulk.validPacketSize, Channel.PacketDriver.mk,
      Channel.PacketDriver.receiveCorrect, Channel.PacketDriver.sendCorrect,
      Channel.PacketDriver.outgoing, Channel.PacketDriver.incoming, Channel.PacketDriver.rxLimit,
      Channel.PacketDriver.txLimit, Channel.transferResult]
  | .serial => usbSignatures% [
      Profile.serial, Serial.Device.mk, Serial.Transport.mk, Bulk.Pair.mk, Bulk.Match.mk,
      Interface.DeviceId.mk, Interface.ClassCode.mk, Serial.Decoder.mk, Serial.Decoder.correct,
      Serial.Decoder.decode, Serial.Decoder.receive]
  | .hidKeys => usbSignatures% [
      Profile.hidKeys, HidKeys.Device.mk, Interface.DeviceId.mk, HidKeys.Usage, HidKeys.usage, HidKeys.Mapping.mk,
      HidKeys.Field.mk, HidKeys.Field.eligible, HidKeys.lookup, HidKeys.KeyDriver.mk, HidKeys.KeyDriver.correct, HidKeys.KeyDriver.assign,
      HidKeys.KeyDriver.bounded, HidKeys.KeyDriver.uniqueKeys, HidKeys.KeyDriver.uniqueUsages]
  | .ecm => usbSignatures% [
      Profile.ecm, Ecm.Device.mk, Ecm.Transport.mk, Ecm.Transport.distinct, Interface.DeviceId.mk,
      Ecm.Protocol.any, Ecm.Protocol.only, Ecm.Protocol.admits, Ecm.Protocol.accepts,
      Ecm.FrameDriver.mk, Ecm.FrameDriver.correct, Ecm.FrameDriver.forward]
  | .ohci => usbSignatures% [
      Profile.ohci, Hardware.OHCI.PciDevice.mk, Hardware.PciId.mk, Hardware.OHCI.qemuPci,
      OhciDriver, standardOhci, RootPortOp.getStatus, RootPortOp.acknowledgeChange,
      Linux.Usb.RootHubDriver.mk, Linux.Usb.RootHubDriver.valid, Linux.Usb.ValidRootPortBodies]

/-- Lean signatures for the constructors, proof fields, and helpers a profile author uses. -/
def Profile.reference (p : Profile) : Json :=
  Json.arr ((commonReference ++ profileReference p).map fun (name, type) =>
    Json.mkObj [("name", .str name), ("type", .str type)])

/-- A small, independently compiled example for translating a protocol to a
    model before there is a concrete device file to inspect. -/
def Profile.examplePackage : Profile → String
  | .interruptInput => "volume-buttons"
  | .commands => "mixed-command"
  | .channel => "packet-channel"
  | .serial => "serial"
  | .hidKeys => "hid-keys"
  | .ecm => "ecm"
  | .ohci => "ohci"

def Profile.authoring (p : Profile) : Json := Json.mkObj [
  ("example", .str s!"examples/usb/{p.examplePackage}/UsbDevice.lean"),
  ("lean_api", p.reference)]

end Driver.Usb
