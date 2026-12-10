import Driver.Hardware.UsbValidation

namespace Driver.Tests.UsbValidation

open Driver.Usb Driver.Usb.Validation

private def finishRole (state : State) (sequence : Nat) (operation : Roles.Operation) :
    Option State := do
  let (work, state) ← state.schedule
  if work != ⟨sequence, operation⟩ then none else state.finishWork work true

private def enumerated (state : State) (role : Roles.DataRole) : Bool :=
  let hubReady := (state.hub.readPort 1).map (·.status.device) ==
    some (.configured .high address configurationValue)
  state.linkRole == some role && state.linkReady && hubReady &&
    state.gadget.link == .configured address configurationValue &&
    state.hub.changeBitmap == 2 && state.storage == .idle

private def deviceAttached : Option State := do
  let detached ← finishRole State.initial 1 (.start .device)
  if detached.openLink.isSome then none else pure ()
  let connected ← detached.connectorEvent (.attach .reverse .sink true)
  let link ← connected.openLink
  let state ← link.enumerate
  if enumerated state .device then some state else none

private def runCommand (state : State) (command : Storage.Command) : Option State := do
  let length := command.transferLength.toNat
  let state ← state.submit command
  let (cbw, state) ← state.transfer .commandWrapper
  let (data, state) ← state.transfer (.data length)
  let (csw, state) ← state.transfer (.statusWrapper ⟨13, 0x53425355, command.tag, 0, 0⟩)
  let stagesMatch :=
    cbw.device.endpoint.direction == .outFromHost &&
    cbw.host.actualLength == 31 && cbw.bot.isNone &&
    data.device.endpoint.direction == Storage.Direction.udcDirection command.direction &&
    data.host.actualLength == length && data.host.clientStatus none == 0 && data.bot.isNone &&
    csw.device.endpoint.direction == .inToHost && csw.host.actualLength == 13 &&
    csw.bot == some (command.tag, .passed length)
  if stagesMatch && state.storage == .idle && state.gadget.udc.pending.isEmpty then some state else none

private def deviceWritten : Option State := do
  let state ← deviceAttached
  let command ← Storage.write10 21 0 7 1 512
  runCommand state command

#guard deviceWritten.isSome

private def switchingToHost : Option (Nat × State) := do
  let state ← deviceWritten
  let command ← Storage.read10 22 0 7 1 512
  let (ticket, state) ← state.queue .inToHost ⟨10, 512, true⟩
  let state ← state.submit command
  let state ← state.connectorEvent (.dataSwap 1 .host)
  if state.linkReady || (state.transfer .commandWrapper).isSome || (state.closeLink).isSome then none
  else some (ticket, state)

private def drainOldDevice : Option (Nat × State) := do
  let (ticket, state) ← switchingToHost
  let (stop, state) ← state.schedule
  if stop != ⟨2, .stop .device⟩ || (state.finishWork stop true).isSome then none else pure ()
  let state ← state.finishWork stop false
  let state ← state.retire ticket
  let (disconnected, state) ← state.closeLink
  if disconnected.requests.map (·.ticket) != [ticket] ||
      disconnected.requests.map (·.status) != [-108] ||
      disconnected.storage != some (22, .disconnected) then none else pure ()
  let state ← finishRole state 3 (.stop .device)
  if (state.finishWork stop true).isSome then none else some (ticket, state)

#guard drainOldDevice.isSome

private def hostRead : Option (Nat × State) := do
  let (oldTicket, state) ← drainOldDevice
  let state ← finishRole state 4 (.start .host)
  let state ← state.openLink
  let state ← state.enumerate
  if !enumerated state .host || (state.retire oldTicket).isSome ||
      state.controller.port.partner.map TypeC.Partner.powerRole != some .sink then none else pure ()
  let command ← Storage.read10 23 0 7 1 512
  let state ← runCommand state command
  some (oldTicket, state)

#guard hostRead.isSome

private def reconnectDevice : Option (Nat × State) := do
  let (oldTicket, state) ← hostRead
  let state ← state.connectorEvent (.detach 1)
  let (_, state) ← state.closeLink
  let state ← finishRole state 5 (.stop .host)
  let state ← finishRole state 6 (.start .device)
  if state.openLink.isSome then none else pure ()
  let state ← state.connectorEvent (.attach .normal .sink true)
  if (state.connectorEvent (.detach 1)).isSome then none else pure ()
  let state ← state.openLink
  let state ← state.enumerate
  if enumerated state .device then some (oldTicket, state) else none

private def removeReconnectedDevice : Option Bool := do
  let (oldTicket, state) ← reconnectDevice
  let (newTicket, state) ← state.queue .inToHost ⟨10, 512, true⟩
  let state := state.beginRemove
  if (state.retire oldTicket).isSome || state.canRelease ||
      (state.connectorEvent (.attach .reverse .source true)).isSome then none else pure ()
  let state ← state.retire newTicket
  let (disconnected, state) ← state.closeLink
  let state ← finishRole state 7 (.stop .device)
  some (oldTicket < newTicket && disconnected.requests.map (·.ticket) == [newTicket] &&
    state.canRelease && state.schedule.isNone && (state.retire newTicket).isNone)

#guard removeReconnectedDevice == some true

end Driver.Tests.UsbValidation
