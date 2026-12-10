import Driver.Targets
import Driver.Tests.CoreCases

open Driver

def main (args : List String) : IO UInt32 := do
  match args with
  | [directory] =>
    let output : System.FilePath := directory
    IO.FS.createDirAll output
    for (name, contents) in Targets.sources ++ [("core_cases.inc", Tests.coreCases)] do
      IO.FS.writeFile (output / name) contents
    return 0
  | _ =>
    IO.eprintln "Usage: emit OUTPUT_DIRECTORY"
    return 2
