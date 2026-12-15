import Driver.Linux.Usb.Channel
import Driver.Proofs.UsbChannel

namespace Driver.Tests.UsbChannel

open Driver.Usb

/-- An independent transport with asymmetric packets and a nonempty
application header. The USB-serial QEMU device uses no OUT header. -/
private def device : Channel.Device where
  transport := {
    id := ⟨⟨0xfeed, 0x3210⟩, ⟨0xff, 2, 0⟩, 1⟩
    rxEndpoint := ⟨3, by decide⟩
    txEndpoint := ⟨4, by decide⟩
    rxPacketSize := ⟨16, by decide⟩
    txPacketSize := ⟨8, by decide⟩ }
  node := ⟨"packet", by decide⟩
  depth := ⟨3, by decide⟩
  timeout := ⟨500, by decide⟩
  expectedIn packet := packet.val.drop 2
  expectedOut bytes := 0x55 :: 0xa3 :: bytes

private def driver : Channel.PacketDriver device where
  skip := ⟨2, by decide⟩
  header := [0x55, 0xa3]
  receiveCorrect := by intro p; rfl
  sendCorrect := by intro bytes; rfl

#guard driver.rxLimit == 14
#guard driver.txLimit == 6
#guard driver.incoming 0 4 [0, 1, 2, 3, 4] == some [2, 3]
#guard driver.incoming 0 5 [0, 1, 2, 3] == none
#guard driver.incoming 0 17 (List.replicate 17 7) == none
#guard driver.incoming (-32) 3 [0, 1, 2] == none
#guard driver.outgoing [] == none
#guard driver.outgoing [1, 2, 3, 4, 5, 6] == some [0x55, 0xa3, 1, 2, 3, 4, 5, 6]
#guard driver.outgoing [1, 2, 3, 4, 5, 6, 7] == none

private def resultCase (dead : Bool) (waited status : Int) (write : Bool) (actual : Nat) : String :=
  let requested := if write then device.transport.txPacketSize.val else device.transport.rxPacketSize.val
  let result := Channel.transferResult dead waited status actual requested write
  indented s!"check_result({dead}, {waited}, {status}, {actual}, {requested}, {write}, {result});"

def cases : String :=
  let pair := device.transport
  lines [s!"#define LEAN_BULK_RX_PACKET {pair.rxPacketSize.val}U",
    s!"#define LEAN_BULK_TX_PACKET {pair.txPacketSize.val}U",
    s!"#define LEAN_BULK_RX_ADDRESS {wordLiteral pair.rxAddress.toNat}",
    s!"#define LEAN_BULK_TX_ADDRESS {wordLiteral pair.txAddress.toNat}"] ++
  Linux.Usb.emitChannelPolicy driver ++ Linux.Usb.channelTransfers ++
  lines ["static void run_policy_cases(void)", "{"] ++
  String.join ([true, false].flatMap fun dead => [-512, 0, 1].flatMap fun waited =>
    [-108, -32, 0, 1].flatMap fun status => [true, false].flatMap fun write =>
      [0, 1, 2, 7, 8, 9, 15, 16, 17].map (resultCase dead waited status write)) ++
  line "}"

end Driver.Tests.UsbChannel
