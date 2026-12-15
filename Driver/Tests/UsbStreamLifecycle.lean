import Driver.Hardware.UsbMouse
import Driver.Linux.Usb.Interrupt
import Driver.Subsystems.Usb.StreamLifecycle

namespace Driver.Tests.UsbStreamLifecycle

open Usb.StreamLifecycle

/-- Host tests exercise the emitted stream and supply the Linux URB boundary. -/
def cases : String := Linux.Usb.emitStream Hardware.UsbMouse.stream

#guard (State.initial.schedule [.suspend, .drain, .openInput false false, .closeInput, .drain,
  .resume true true]).map (fun (effects, state) =>
    (!effects.any (·.transfer.attemptsSubmission), state == .initial)) == some (true, true)

#guard (State.initial.schedule [.suspend, .drain, .openInput false false, .resume true true]) ==
  some ([{}, { transfer := .drained }, {}, { transfer := .initialSubmit true, endpointValid := some true }],
    { opened := true, transfer := { phase := .opened, request := .submitted } })

private def overlappingCallbacks : List Usb.StreamLifecycle.Event :=
  [.openInput true true, .beginCompletion .deliverAndResubmit, .finishCompletion true,
    .beginCompletion .deliverAndResubmit, .suspend, .finishCompletion true]

#guard (State.initial.schedule (overlappingCallbacks ++ [.returnCallback, .drain])).isNone
#guard (State.initial.schedule (overlappingCallbacks ++ [.resume true true])).isNone
#guard (State.initial.schedule (overlappingCallbacks ++
  [.returnCallback, .returnCallback, .drain, .resume true true])).map (fun (effects, state) =>
    (effects[5]?, state.transfer.request, state.transfer.returning)) ==
  some (some { transfer := .completion false none }, .submitted, 0)

#guard (State.initial.schedule [.openInput true true, .preReset, .beginCompletion .stop,
  .finishCompletion false, .returnCallback, .drain, .closeInput, .drain,
  .postReset true true true]).map (fun (effects, state) => (effects.getLast?, state)) ==
  some (some { endpointValid := some true, setupOK := some true }, .initial)

#guard (State.initial.schedule [.suspend, .drain, .preReset, .drain, .openInput true true,
  .postReset true true true]).map (fun (effects, state) =>
    (effects.getLast?, state.opened, state.suspended, state.transfer.request)) ==
  some (some { endpointValid := some true, setupOK := some true }, true, true, .idle)

#guard (State.initial.schedule [.suspend, .drain, .openInput true true,
  .resetResume false true true]).map (fun (effects, state) =>
    (effects.getLast?, state.opened, state.resetFailed, state.transfer.request)) ==
  some (some { endpointValid := some false, failed := true }, true, true, .idle)

#guard (State.initial.schedule [.suspend, .drain, .openInput true true, .resetResume true false true,
  .suspend, .drain, .resume true true, .preReset, .drain, .postReset true true false]).map
  (fun (effects, state) => (effects[3]?, effects[6]?, effects.getLast?, state.transfer.request)) ==
  some (some { endpointValid := some true, setupOK := some false, failed := true },
    some { failed := true },
    some { transfer := .initialSubmit false, endpointValid := some true, setupOK := some true,
           failed := true }, .idle)

#guard (State.initial.schedule [.suspend, .drain, .openInput true true, .disconnect, .drain,
  .resume true true]).isNone
#guard (State.initial.schedule [.preReset, .drain, .disconnect, .drain,
  .postReset true true true]).isNone
#guard (State.initial.schedule [.suspend, .drain, .disconnect, .drain, .release]).map
  (fun (_, state) => state.transfer.bufferOwner) == some .released

end Driver.Tests.UsbStreamLifecycle
