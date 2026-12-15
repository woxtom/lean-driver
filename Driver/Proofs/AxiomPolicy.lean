import Lean.Elab.Command
import Lean.Util.CollectAxioms

namespace Driver.Proofs

open Lean Elab Command

def allowedAxioms : Array Name := #[``propext, ``Quot.sound, ``Classical.choice]

/-- Follow definitions as well as theorems. This includes proof fields of
bindings and handles programs supplied outside the library. -/
def checkBinding (root : Name) : CommandElabM Unit := do
  for axiomName in ← collectAxioms root do
    unless allowedAxioms.contains axiomName do
      throwError "Binding {root} depends on unexpected axiom {axiomName}"

end Driver.Proofs
