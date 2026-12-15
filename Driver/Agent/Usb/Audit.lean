import Driver.Agent.Usb.Capabilities
import Driver.Proofs.AxiomPolicy

namespace Driver.Usb

open Lean Elab Command

/-- Standalone packages may be outside the project module tree. Check the
declared owners, exact proof roots and every theorem advertised by the catalog. -/
def checkPublicRoot (name owner : Name) : CommandElabM Unit := do
  let env ← getEnv
  let some idx := env.getModuleIdxFor? name | throwError "Expected {name} in {owner}"
  unless env.allImportedModuleNames[idx.toNat]! == owner do
    throwError "{name} must be defined in {owner}.lean"
  Driver.Proofs.checkBinding name

def checkCatalog : CommandElabM Unit := do
  let env ← getEnv
  for profile in Profile.all do
    for theoremName in profile.guarantees do
      let some (.thmInfo _) := env.find? theoremName
        | throwError "Expected theorem {theoremName} for profile {profile.id}"
      Driver.Proofs.checkBinding theoremName

def writeDescription (device : DeviceSpec) (out : System.FilePath) : IO Unit := do
  IO.FS.writeFile (out / "name") device.name.val
  IO.FS.writeFile (out / "profile") device.profile.id
  IO.FS.writeFile (out / "catalog.json") Catalog.contents

end Driver.Usb
