import Driver.Subsystems.Usb.Commands

namespace Driver.Usb.Commands

open Interface

theorem BulkEndpoint.addressRange {direction : Direction} (ep : BulkEndpoint direction) :
    0 < ep.address ∧ ep.address ≤ 255 := by
  have bounded := ep.number.property
  cases direction <;> simp [BulkEndpoint.address, Direction.requestBit] <;> omega

theorem BulkEndpoint.accepted {direction : Direction} {ep : BulkEndpoint direction}
    {descriptor : Endpoint} (h : ep.accepts descriptor = true) :
    descriptor.address.toNat = ep.address ∧ descriptor.transferType = 2 ∧
      descriptor.direction = direction ∧ descriptor.number ≠ 0 := of_decide_eq_true h

theorem InterruptEndpoint.addressRange {direction : Direction} (ep : InterruptEndpoint direction) :
    0 < ep.address ∧ ep.address ≤ 255 := by
  have bounded := ep.number.property
  cases direction <;> simp [InterruptEndpoint.address, Direction.requestBit] <;> omega

theorem InterruptEndpoint.accepted {direction : Direction} {ep : InterruptEndpoint direction}
    {width : Nat} {descriptor : Endpoint} (accepted : ep.accepts width descriptor = true) :
    descriptor.address.toNat = ep.address ∧ descriptor.direction = direction ∧
      descriptor.number ≠ 0 ∧ descriptor.transferType = 3 ∧ descriptor.interval ≠ 0 ∧
      0 < descriptor.packetBytes ∧ width ≤ descriptor.packetBytes := by
  simp only [accepts, MessageKind.accepts, Bool.and_eq_true, decide_eq_true_eq] at accepted
  exact ⟨accepted.1.1, accepted.1.2.1, accepted.1.2.2, accepted.2⟩

theorem Profile.preflightIff {width : ResponseWidth} (profile : Profile width) (routed : List Endpoint) :
    profile.preflight routed = true ↔
      ∀ req ∈ profile.requirements, ∃ ep ∈ routed, req.accepts ep = true := by
  simp [preflight]

theorem CommandDriver.uniqueTransferKind {device : Device} (driver : CommandDriver device)
    {a b : Requirement} (first : a ∈ driver.profile.requirements)
    (second : b ∈ driver.profile.requirements) (same : a.address = b.address) :
    a.kind = b.kind := by
  have consistent := driver.compatible
  simp only [Profile.consistentEndpoints, List.all_eq_true, decide_eq_true_eq] at consistent
  exact consistent a first b second same

theorem ControlSetup.requestLength {direction : Direction} (setup : ControlSetup direction)
    (length : Nat) (bounded : length ≤ 512) : (setup.requestFor length bounded).length.toNat = length := by
  cases setup
  simp [requestFor, UInt16.toNat_ofNat, Nat.mod_eq_of_lt (show length < 65536 by omega)]

private theorem capacityBounds (setup : List Output) (width : ResponseWidth) :
    let cap := setup.foldr (fun output n => max output.width n) width.val
    width.val ≤ cap ∧ cap ≤ 512 ∧ ∀ output ∈ setup, output.width ≤ cap := by
  induction setup with
  | nil => simp [width.property.2]
  | cons head rest ih =>
    simp only [List.foldr_cons, List.mem_cons]
    refine ⟨Nat.le_trans ih.1 (Nat.le_max_right _ _),
      Nat.max_le.mpr ⟨head.bounded, ih.2.1⟩, ?_⟩
    intro output member
    rcases member with rfl | tail
    · exact Nat.le_max_left _ _
    · exact Nat.le_trans (ih.2.2 _ tail) (Nat.le_max_right _ _)

theorem Profile.bufferBounds {width : ResponseWidth} (profile : Profile width) :
    width.val ≤ profile.capacity ∧ profile.capacity ≤ 512 ∧
      ∀ output ∈ profile.setup.val, output.width ≤ profile.capacity :=
  capacityBounds profile.setup.val width

theorem Completion.exactSuccess {requested : Nat} {result : Interface.Completion requested} :
    exact result = 0 ↔ result.status = 0 ∧ result.actualLength = requested := by
  by_cases status : result.status = 0 <;> by_cases length : result.actualLength = requested <;>
    simp [exact, status, length]

theorem Completion.exactError {requested : Nat} {result : Interface.Completion requested}
    (failed : result.status ≠ 0) : exact result = result.status := by
  simp [exact, failed]

theorem Completion.exactShort {requested : Nat} {result : Interface.Completion requested}
    (short : result.short = true) : exact result = -121 := by
  obtain ⟨status, length⟩ := Interface.Completion.shortSuccess short
  simp [exact, status, Nat.ne_of_lt length]

theorem runSetupSuccess (execute : Results)
    (setup : List Step) :
    runSetup execute setup = 0 ↔ ∀ op ∈ setup, Completion.exact (execute op) = 0 := by
  induction setup with
  | nil => simp [runSetup]
  | cons head rest ih =>
    constructor
    · intro complete op member
      by_cases passed : Completion.exact (execute head) = 0
      · rcases List.mem_cons.mp member with rfl | tail
        · exact passed
        · exact (ih.mp (by simpa [runSetup, passed] using complete)) op tail
      · simp [runSetup, passed] at complete
    · intro complete
      have headPassed := complete head (by simp)
      have tailPassed := ih.mpr (fun op member => complete op (List.mem_cons_of_mem _ member))
      simp [runSetup, headPassed, tailPassed]

theorem setupTraceComplete (execute : Results)
    (setup : List Step) (complete : runSetup execute setup = 0) :
    setupTrace execute setup = setup.map (·.1.submission) := by
  induction setup with
  | nil => rfl
  | cons head rest ih =>
    have setupDone := (runSetupSuccess execute (head :: rest)).mp complete
    have headPassed := setupDone head (by simp)
    have tailPassed := (runSetupSuccess execute rest).mpr
      (fun op member => setupDone op (List.mem_cons_of_mem _ member))
    simp [setupTrace, headPassed, ih tailPassed]

theorem Reply.published {device : Device} (driver : CommandDriver device)
    {reply : Reply device.responseWidth.val} {view : ByteView device.responseWidth.val}
    (published : reply.publish driver = .ok view) :
    reply.completion.status = 0 ∧ reply.bytes.length = device.responseWidth.val ∧
      ByteView.fromList device.responseWidth.val reply.bytes = some view ∧
      device.validResponse view := by
  by_cases exactStatus : Completion.exact reply.completion = 0
  · obtain ⟨status, length⟩ := Completion.exactSuccess.mp exactStatus
    cases found : ByteView.fromList device.responseWidth.val reply.bytes with
    | none => simp [publish, exactStatus, found] at published
    | some bytes =>
      by_cases checked : checksPass driver.checks.val bytes = true
      · simp [publish, exactStatus, found, checked] at published
        subst view
        exact ⟨status, reply.initialized.trans length, rfl, (driver.responseCorrect bytes).mp checked⟩
      · simp [publish, exactStatus, found, checked] at published
  · simp [publish, exactStatus] at published

/-- A full, successfully received response satisfying the model always
passes the generated byte tests. -/
theorem Reply.accepted {device : Device} (driver : CommandDriver device)
    {reply : Reply device.responseWidth.val} {view : ByteView device.responseWidth.val}
    (success : reply.completion.status = 0)
    (read : ByteView.fromList device.responseWidth.val reply.bytes = some view)
    (valid : device.validResponse view) : reply.publish driver = .ok view := by
  have fits : device.responseWidth.val ≤ reply.bytes.length := by
    by_cases short : device.responseWidth.val ≤ reply.bytes.length
    · exact short
    rw [ByteView.short _ (Nat.lt_of_not_ge short)] at read
    contradiction
  have exactLength : reply.completion.actualLength = device.responseWidth.val :=
    Nat.le_antisymm reply.completion.lengthValid (reply.initialized ▸ fits)
  have ok := Completion.exactSuccess.mpr ⟨success, exactLength⟩
  simp [publish, ok, read, (driver.responseCorrect view).mpr valid]

theorem CommandDriver.satisfiable {device : Device} (driver : CommandDriver device) :
    ∃ view, device.validResponse view ∧ checksPass driver.checks.val view = true :=
  ⟨_, (driver.responseCorrect _).mp driver.feasible, driver.feasible⟩

/-- Successful publication follows all setup operations in profile order and an
exact final response. The static trace's fields and the checked response match
the authored device contract. -/
theorem CommandDriver.executed {device : Device} (driver : CommandDriver device)
    (output : Results)
    (input : Unit → Reply device.responseWidth.val) {view : ByteView device.responseWidth.val}
    (success : driver.execute output input = .ok view) :
    driver.attemptTrace output = device.expectedTrace ∧
      (∀ op ∈ driver.profile.steps,
        (output op).status = 0 ∧ (output op).actualLength = op.1.width) ∧
      (input ()).completion.status = 0 ∧
      (input ()).bytes.length = device.responseWidth.val ∧
      ByteView.fromList device.responseWidth.val (input ()).bytes = some view ∧
      device.validResponse view := by
  by_cases sent : runSetup output driver.profile.steps = 0
  · have setupDone := (runSetupSuccess output driver.profile.steps).mp sent
    simp [execute, sent] at success
    have trace : driver.attemptTrace output = driver.profile.trace := by
      simp [attemptTrace, Profile.trace, sent, setupTraceComplete output _ sent]
    exact ⟨trace.trans driver.traceCorrect,
      fun op member => Completion.exactSuccess.mp (setupDone op member),
      Reply.published driver success⟩
  · simp [execute, sent] at success

theorem CommandDriver.setupError {device : Device} (driver : CommandDriver device)
    (output : Results)
    (input : Unit → Reply device.responseWidth.val)
    (failed : runSetup output driver.profile.steps ≠ 0) :
    driver.execute output input = .error (runSetup output driver.profile.steps) := by
  simp [execute, failed]

theorem CommandDriver.missingEndpoint {device : Device} (driver : CommandDriver device)
    {routed : List Endpoint} (output : Results) (input : Unit → Reply device.responseWidth.val)
    {req : Requirement} (required : req ∈ driver.profile.requirements)
    (missing : ∀ ep ∈ routed, req.accepts ep ≠ true) :
    driver.transact routed output input = ([], .error (-19)) := by
  have failed : driver.profile.preflight routed ≠ true := by
    intro ok
    obtain ⟨ep, mem, accepted⟩ := (driver.profile.preflightIff routed).mp ok req required
    exact missing ep mem accepted
  simp [transact, failed]

theorem CommandDriver.transacted {device : Device} (driver : CommandDriver device)
    {routed : List Endpoint} (output : Results) (input : Unit → Reply device.responseWidth.val)
    {trace : List Submission} {view : ByteView device.responseWidth.val}
    (success : driver.transact routed output input = (trace, .ok view)) :
    (∀ req ∈ driver.profile.requirements, ∃ ep ∈ routed, req.accepts ep = true) ∧
      trace = device.expectedTrace ∧ device.validResponse view := by
  unfold transact at success
  split at success
  · rename_i ready
    obtain ⟨attempt, done⟩ := Prod.mk.inj success
    obtain ⟨sent, _, _, _, _, valid⟩ := driver.executed output input done
    exact ⟨(driver.profile.preflightIff routed).mp ready, attempt.symm.trans sent, valid⟩
  · cases (Prod.mk.inj success).2

theorem admitReadTransaction {width : ResponseWidth} {offset : Int} {count : Nat}
    {locked configured : Bool} (admitted : admitRead width offset count locked configured = .transact) :
    offset = 0 ∧ width.val ≤ count ∧ locked = true ∧ configured = true := by
  unfold admitRead at admitted
  split at admitted <;> try contradiction
  split at admitted <;> try contradiction
  split at admitted <;> try contradiction
  split at admitted <;> try contradiction
  split at admitted <;> try contradiction
  rename_i _ start enough acquired attached
  have zero : offset = 0 := by
    by_cases atStart : offset = 0
    · exact atStart
    · exact False.elim (start (Or.inl atStart))
  exact ⟨zero, Nat.le_of_not_gt enough, by simpa using acquired, by simpa using attached⟩

end Driver.Usb.Commands
