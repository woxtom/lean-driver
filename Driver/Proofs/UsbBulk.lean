import Driver.Subsystems.Usb.Bulk

namespace Driver.Usb.Bulk

theorem Match.accepts_exactly (id : Match) (deviceClass number : UInt8)
    (device : Interface.DeviceId) (code : Interface.ClassCode) :
    id.interfaceMatch.accepts deviceClass device code number = true ↔
      id.device = device ∧ id.interface = code ∧ id.number = number := by
  simp [Match.interfaceMatch, Interface.Match.accepts, and_left_comm, and_comm, and_assoc]

theorem Pair.addressBounds (t : Pair) :
    0x81 ≤ t.rxAddress.toNat ∧ t.rxAddress.toNat ≤ 0x8f ∧
    1 ≤ t.txAddress.toNat ∧ t.txAddress.toNat ≤ 15 := by
  have rx := t.rxEndpoint.property
  have tx := t.txEndpoint.property
  simp only [Pair.rxAddress, Pair.txAddress, UInt8.toNat_add, UInt8.toNat_ofNat, UInt8.toNat_ofNat']
  omega

theorem Pair.acceptedPair {t : Pair} {endpoints : List Interface.Endpoint}
    (accepted : t.acceptsEndpoints endpoints = true) :
    ∃ rx tx, (endpoints = [rx, tx] ∨ endpoints = [tx, rx]) ∧
      rx.address = t.rxAddress ∧ rx.attributes = 2 ∧ rx.maxPacketSize.toNat = t.rxPacketSize.val ∧
      tx.address = t.txAddress ∧ tx.attributes = 2 ∧ tx.maxPacketSize.toNat = t.txPacketSize.val := by
  match endpoints with
  | [first, second] =>
    rcases Bool.or_eq_true_iff.mp accepted with forward | reverse
    · simp only [Pair.acceptsPair, Bool.and_eq_true_iff, acceptsEndpoint, decide_eq_true_eq] at forward
      obtain ⟨⟨rxAddr, rxType, rxSize⟩, ⟨txAddr, txType, txSize⟩⟩ := forward
      exact ⟨first, second, Or.inl rfl, rxAddr, rxType, rxSize, txAddr, txType, txSize⟩
    · simp only [Pair.acceptsPair, Bool.and_eq_true_iff, acceptsEndpoint, decide_eq_true_eq] at reverse
      obtain ⟨⟨rxAddr, rxType, rxSize⟩, ⟨txAddr, txType, txSize⟩⟩ := reverse
      exact ⟨second, first, Or.inr rfl, rxAddr, rxType, rxSize, txAddr, txType, txSize⟩
  | [] | [_] | _ :: _ :: _ :: _ => exact False.elim (by contradiction)

end Driver.Usb.Bulk
