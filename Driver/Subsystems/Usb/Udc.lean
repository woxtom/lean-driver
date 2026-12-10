import Std

namespace Driver.Usb.Udc

inductive Direction where
  | inToHost | outFromHost
  deriving DecidableEq, Repr

def Direction.reverse : Direction → Direction
  | .inToHost => .outFromHost
  | .outFromHost => .inToHost

structure EndpointAddress where
  number : { number : Nat // 0 < number ∧ number ≤ 15 }
  direction : Direction
  deriving DecidableEq, Repr

inductive TransferType where
  | bulk | interrupt | isochronous
  deriving DecidableEq, Repr

structure Endpoint where
  address : EndpointAddress
  transferType : TransferType
  maxPacket : { size : Nat // 0 < size ∧ size ≤ 1024 }
  halted : Bool := false
  deriving DecidableEq, Repr

structure Request where
  id : Nat
  length : Nat
  shortNotOk : Bool := false
  deriving DecidableEq, Repr

/-- Each enqueue receives a new ticket so stale controller events cannot refer to
    a request that was requeued by its completion handler. -/
structure Owned where
  ticket : Nat
  endpoint : EndpointAddress
  request : Request
  hardwareMayAccess : Bool := true
  deriving DecidableEq, Repr

structure Completion where
  ticket : Nat
  endpoint : EndpointAddress
  request : Request
  status : Int
  actual : Nat
  deriving DecidableEq, Repr

structure State where
  endpoints : List Endpoint := []
  pending : List Owned := []
  nextTicket : Nat := 0
  deriving DecidableEq, Repr

def State.endpoint (state : State) (address : EndpointAddress) : Option Endpoint :=
  state.endpoints.find? (·.address == address)

def State.owner (state : State) (ticket : Nat) : Option Owned :=
  state.pending.find? (·.ticket == ticket)

/-- The caller confirms controller capabilities and link-speed packet limits. -/
def State.enable (state : State) (endpoint : Endpoint) : Option State :=
  if (state.endpoint endpoint.address).isSome then none
  else some { state with endpoints := { endpoint with halted := false } :: state.endpoints }

def State.setHalt (state : State) (address : EndpointAddress) (halt : Bool) : Option State := do
  let endpoint ← state.endpoint address
  if endpoint.transferType = .isochronous ∨
      (halt && address.direction == .inToHost && state.pending.any (·.endpoint == address)) then none
  else some { state with endpoints := state.endpoints.map fun current =>
    if current.address = address then { current with halted := halt } else current }

def State.queue (state : State) (address : EndpointAddress) (request : Request) : Option (Nat × State) := do
  let endpoint ← state.endpoint address
  if endpoint.halted || state.pending.any (fun owned => owned.request.id == request.id) then none
  else
    let ticket := state.nextTicket
    let owned : Owned := { ticket, endpoint := address, request }
    some (ticket, { state with pending := state.pending ++ [owned], nextTicket := ticket + 1 })

/-- Call after hardware has stopped all accesses to this request's descriptors
    and buffer. Retire precedes normal and cancelled completions. -/
def State.retire (state : State) (ticket : Nat) : Option State := do
  let owned ← state.owner ticket
  if !owned.hardwareMayAccess then none
  else some { state with pending := state.pending.map fun current =>
    if current.ticket = ticket then { current with hardwareMayAccess := false } else current }

private def Owned.completion (owned : Owned) (status : Int) (actual : Nat) : Completion :=
  ⟨owned.ticket, owned.endpoint, owned.request, status, actual⟩

/-- Give back transfers in endpoint queue order. An explicitly dequeued
    request can be given back before older transfers on the same endpoint. -/
def State.giveback (state : State) (ticket : Nat) (status : Int) (actual : Nat) :
    Option (Completion × State) := do
  let owned ← state.owner ticket
  let first := state.pending.find? (·.endpoint == owned.endpoint)
  let outOfOrder := status != -104 && first.map (·.ticket) != some ticket
  if owned.hardwareMayAccess || outOfOrder || decide (actual > owned.request.length ∨ 0 < status) then none
  else
    let short := status == 0 && owned.endpoint.direction == .outFromHost &&
      owned.request.shortNotOk && decide (actual < owned.request.length)
    let completion := owned.completion (if short then -121 else status) actual
    let remaining := state.pending.filter (·.ticket != ticket)
    some (completion, { state with pending := remaining })

def State.dequeue (state : State) (ticket : Nat) (actual : Nat) : Option (Completion × State) :=
  state.giveback ticket (-104) actual

/-- Disable one endpoint and return all its queued requests in FIFO order. Each
    request must have been retired before the disable and completion callbacks. -/
def State.disable (state : State) (address : EndpointAddress) : Option (List Completion × State) := do
  let _ ← state.endpoint address
  let requests := state.pending.filter (·.endpoint == address)
  if requests.any (·.hardwareMayAccess) then none
  else
    let completed := requests.map (·.completion (-108) 0)
    some (completed, { state with
      endpoints := state.endpoints.filter (·.address != address)
      pending := state.pending.filter (·.endpoint != address) })

/-- Configuration replacement, reset and disconnect drain all general endpoints
    after the UDC quiesces DMA. The monotone ticket allocator survives a reset. -/
def State.shutdown (state : State) : Option (List Completion × State) :=
  if state.pending.any (·.hardwareMayAccess) then none
  else some (state.pending.map (·.completion (-108) 0), { state with endpoints := [], pending := [] })

theorem State.givebackRequiresRetirement (state : State) (ticket : Nat) (status : Int) (actual : Nat)
    (accepted : state.giveback ticket status actual = some (completion, next)) :
    ∃ owned, state.owner ticket = some owned ∧ owned.hardwareMayAccess = false := by
  unfold State.giveback at accepted
  cases found : state.owner ticket with
  | none => simp [found] at accepted
  | some owned =>
    refine ⟨owned, rfl, ?_⟩
    cases busy : owned.hardwareMayAccess <;> simp_all

theorem State.givebackConsumesTicket (state : State) (ticket : Nat) (status : Int) (actual : Nat)
    (accepted : state.giveback ticket status actual = some (completion, next)) :
    next.owner ticket = none := by
  unfold State.giveback at accepted
  cases found : state.owner ticket with
  | none => simp [found] at accepted
  | some owned =>
    simp [found] at accepted
    rw [← accepted.2.2]
    apply List.find?_eq_none.mpr
    intro request present
    have filtered : (request.ticket != ticket) = true := (List.mem_filter.mp present).2
    simpa using filtered

theorem State.shutdownClearsOwnership (state : State)
    (accepted : state.shutdown = some (completed, next)) :
    next.pending = [] ∧ next.endpoints = [] ∧ next.nextTicket = state.nextTicket := by
  unfold State.shutdown at accepted
  split at accepted
  · contradiction
  · cases accepted
    exact ⟨rfl, rfl, rfl⟩

end Driver.Usb.Udc
