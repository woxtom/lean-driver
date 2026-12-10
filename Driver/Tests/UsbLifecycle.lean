import Driver.Subsystems.Usb.Gadget

namespace Driver.Tests.UsbLifecycle

open Driver.Usb

private def address : Core.Address := ⟨7, by decide⟩
private def configuration : Core.Configuration := ⟨1, by decide⟩

private def hubSteps (hub : Core.Hub) (events : List (Nat × Core.PortEvent)) : Option Core.Hub :=
  events.foldlM (fun state (port, event) => state.step port event) hub

private def hubEnumeration : Option Bool := do
  let hub ← hubSteps (Core.Hub.initial 2)
    [(1, .powerOn), (2, .powerOn), (1, .connect .high), (2, .connect .full), (1, .startReset)]
  let locked := (hub.step 2 .startReset).isNone
  let hub ← hubSteps hub
    [(1, .finishReset), (1, .assignAddress address), (1, .selectConfiguration (some configuration)),
      (2, .startReset), (2, .finishReset)]
  let collision := (hub.step 2 (.assignAddress address)).isNone
  let allChanged := hub.changeBitmap == 6
  let hub ← hubSteps hub
    [(1, .disconnect), (2, .assignAddress address), (2, .clearChange .connection), (2, .clearChange .reset)]
  let port ← hub.readPort 2
  some (locked && collision && allChanged && hub.changeBitmap == 2 &&
    port.status.device.address == some address)

#guard hubEnumeration == some true

private def setAddress : Gadget.SetupPacket := ⟨0, 5, 7, 0, 0⟩
private def setConfiguration : Gadget.SetupPacket := ⟨0, 9, 1, 0, 0⟩
private def getDescriptor : Gadget.SetupPacket := ⟨128, 6, 256, 0, 18⟩

#guard Gadget.SetupPacket.decode [128, 6, 0, 1, 0, 0, 18, 0] == some getDescriptor
#guard (Gadget.SetupPacket.decode [128, 6, 0, 1, 0, 0, 18]).isNone

private def addressGadget : Option Gadget.State := do
  let powered ← Gadget.State.connect {}
  let (_, state) ← powered.reset
  let (generation, waiting) ← state.receiveSetup setAddress [configuration]
  if waiting.link != .defaultAddress || (waiting.finishStatus generation .outFromHost).isSome then none
  else (waiting.finishStatus generation .inToHost).map Prod.snd

private def configureGadget (state : Gadget.State) : Option Gadget.State := do
  let (generation, waiting) ← state.receiveSetup setConfiguration [configuration]
  (waiting.finishStatus generation .inToHost).map Prod.snd

private def descriptorTransfer (state : Gadget.State) : Option Gadget.State := do
  let (generation, waiting) ← state.receiveSetup getDescriptor [configuration]
  if (waiting.finishStatus state.generation .inToHost).isSome || (waiting.replySetup generation 19).isSome then none
  else do
    let data ← waiting.replySetup generation 18
    let status ← data.finishData generation .inToHost 18
    (status.finishStatus generation .outFromHost).map Prod.snd

private def gadgetControl : Option Bool := do
  let state ← addressGadget
  let state ← configureGadget state
  let state ← descriptorTransfer state
  some (state.link == .configured address configuration && state.control == .idle)

#guard gadgetControl == some true

private def endpoint : Udc.Endpoint :=
  ⟨⟨⟨2, by decide⟩, .outFromHost⟩, .bulk, ⟨512, by decide⟩, false⟩

private def udcTransfers : Option Bool := do
  let request : Udc.Request := ⟨4, 32, true⟩
  let state ← Udc.State.enable {} endpoint
  let (first, state) ← state.queue endpoint.address request
  let duplicate := (state.queue endpoint.address request).isNone
  let (second, state) ← state.queue endpoint.address { request with id := 5 }
  let state ← state.retire second
  let fifo := (state.giveback second 0 32).isNone
  let quiescent := (state.shutdown).isNone && (state.giveback first 0 31).isNone
  let state ← state.retire first
  let (completed, state) ← state.giveback first 0 31
  let (reused, state) ← state.queue endpoint.address request
  let noStale := (state.giveback first 0 31).isNone
  let state ← state.retire reused
  let (shutdown, state) ← state.shutdown
  some (duplicate && fifo && quiescent && completed.status == -121 && noStale &&
    shutdown.map (·.ticket) == [second, reused] && shutdown.all (·.status == -108) &&
    state.pending.isEmpty && state.endpoints.isEmpty && first < reused)

#guard udcTransfers == some true

end Driver.Tests.UsbLifecycle
