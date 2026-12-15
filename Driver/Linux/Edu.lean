import Driver.Linux.AsyncDma
import Driver.Proofs.Edu

namespace Driver.Linux.Edu

/-- QEMU must expose the same address width via dma_mask=0xffffffff. -/
def binding : AsyncDma.PciBinding Hardware.Edu.spec :=
  ⟨"lean-edu", 0x1234, 0x11e8, Driver.Edu.driver⟩

end Driver.Linux.Edu
