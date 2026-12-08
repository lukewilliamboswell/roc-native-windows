// -*- mode: Bluespec; -*-

/**
 * Formal model of the typed heap of host-owned handles: the crate
 * `host-handles` (`host/crates/host-handles`). One model, one crate.
 *
 * Design: `docs/internal/h0-host-owned-handles.md`, points 1-10. Vocabulary:
 * `slot.rs` (`SlotState`, `Owner`), `token.rs` (`SlotRef`: slot and
 * generation), `ledger.rs` (the per-owner lists retired on a stop),
 * `guard.rs` (the two-step retire inside the dealloc guard on a worker
 * fiber; page drops deferred past the engine's batch), `reap.rs` (the
 * reaper runs destructors and frees slots with the generation bumped).
 *
 * Scope:
 * - One exclusive kind (connections, processes) with four slots, a global
 *   cap of three resources (live plus retired) and a per-owner cap of two.
 *   Shared kinds (files) differ only in that sending copies access; they are
 *   not modelled here.
 * - Each slot is one Roc `Box(U64)`: `boxLive` says Roc still holds it.
 *   Dropping its last reference is `roc_dealloc`. Tokens are values Roc may
 *   copy freely and keep after the box is gone, so they are kept as a set.
 * - Request 1 has attempts 1 and 2 (attempt 2 runs only after attempt 1 is
 *   evicted); request 2 has attempt 3.
 * - A worker attempt's drop of a request-carried handle is not modelled:
 *   request handles are retired when the request ends (point 9, re-run).
 * - Dropping a box is one step (`roc_dealloc` marks the slot dropped in one
 *   compare-and-swap); the drop is published to the retire stack later by
 *   the slot's owner: the page at the end of the engine's batch (the batch
 *   rule), an attempt at its next hosted effect or once its answer has been
 *   read (the answer rule: Roc frees a returned handle's box before the
 *   host reads the answer), or a stop through the owner's ledger. So no
 *   abandon can leave a slot half retired.
 */
module host_handles {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// Slot indices of the one kind modelled.
  pure val SLOTS: Set[int] = Set(1, 2, 3, 4)

  /// A slot whose generation reached this is never minted again (bounds the
  /// state space; the token's generation is 32 bits in the host).
  pure val GEN_MAX: int = 3

  /// `KindSpec.global_cap` and `KindSpec.per_owner_cap`.
  pure val GLOBAL_CAP: int = 3
  pure val PER_OWNER_CAP: int = 2

  /// Worker requests and their attempts.
  pure val REQS: Set[int] = Set(1, 2)
  pure val ATTS: Set[int] = Set(1, 2, 3)
  pure val ATT_REQ: int -> int = Map(1 -> 1, 2 -> 1, 3 -> 2)
  /// The attempt that must have ended before this one may start (0: none).
  pure val ATT_PREV: int -> int = Map(1 -> 0, 2 -> 1, 3 -> 0)

  /// Resource identities (ghost).
  pure val MAX_RES: int = 12
  pure val RES_IDS: Set[int] = 1.to(MAX_RES)

  /// `slot::SlotState`.
  type SlotState =
    | Free
    | Live
    | Moved
    | Retired

  /// `slot::Owner`; requests and attempts by number.
  type Owner =
    | NoOwner
    | Page
    | Req(int)
    | Att(int)

  type AttPhase =
    | NotStarted
    | Running
    | Ended

  type ReqPhase =
    | Idle
    | Queued
    | Active
    | Done

  /// One slot: its 16 bytes are the box; the rest is the kind's metadata.
  type SlotRec = { state: SlotState, gen: int, owner: Owner, res: int, boxLive: bool, dropped: bool }

  /// `token::SlotRef`.
  type Ref = { slot: int, gen: int }

  /// A token value Roc holds, with the ghost resource it was minted for.
  type Tok = { slot: int, gen: int, res: int, holder: Owner }

  // =========================================================================
  // 2. State Variables
  // =========================================================================

  /// The kind's slots.
  var slot: int -> SlotRec
  /// The lock-free retire stack (multi-producer, reaper-only consumer).
  var retireStack: List[int]
  /// Slots the reaper has taken off the stack and is destroying.
  var reaping: Set[int]
  /// An engine batch is open; the slots its tokens name, as at its start.
  var batchOpen: bool
  var batchRefs: Set[Ref]
  /// The per-owner lists (`ledger::OwnerLedger`).
  var attLedger: int -> Set[Ref]
  var reqLedger: int -> Set[Ref]
  /// Attempts parked at the cap until the reaper frees a slot (H7).
  var capWaiting: Set[int]
  var attPhase: int -> AttPhase
  var reqPhase: int -> ReqPhase
  /// Every token value ever handed to Roc.
  var tokens: Set[Tok]

  /// Ghost observers.
  var nextRes: int
  var resHolder: int -> Owner
  var destroyCount: int -> int
  var badUse: bool
  var stopHitOther: bool
  var lastAction: str

  // =========================================================================
  // 3. Pure Helpers
  // =========================================================================

  pure def holdsResource(st: SlotState): bool = st == Live or st == Retired

  pure def freedRec(r: SlotRec): SlotRec =
    { state: Free, gen: r.gen + 1, owner: NoOwner, res: 0, boxLive: false, dropped: false }

  pure def listHas(l: List[int], x: int): bool = l.foldl(false, (acc, y) => acc or y == x)

  /// Retire, on a stop or an end, every slot in `refs` that is still live at
  /// the recorded generation; release only the slot of one that moved.
  /// Deliberately checks the generation only, not the owner, and reports in
  /// `hitOther` whether that ever retired a slot of another owner.
  pure def retireLedger(
    slots: int -> SlotRec,
    refs: Set[Ref],
    who: Owner
  ): { slots: int -> SlotRec, pushed: List[int], hitOther: bool } =
    refs.fold({ slots: slots, pushed: List(), hitOther: false }, (acc, ref) => {
      val rec = acc.slots.get(ref.slot)
      if (rec.gen != ref.gen) acc
      else if (rec.state == Live)
        {
          slots: acc.slots.put(ref.slot, { ...rec, state: Retired, boxLive: false, dropped: false }),
          pushed: acc.pushed.append(ref.slot),
          hitOther: acc.hitOther or rec.owner != who,
        }
      else if (rec.state == Moved)
        { ...acc, slots: acc.slots.put(ref.slot, freedRec(rec)) }
      else acc
    })

  def resCount: int = SLOTS.filter(s => holdsResource(slot.get(s).state)).size()

  def ownerCount(o: Owner): int =
    SLOTS.filter(s => holdsResource(slot.get(s).state) and slot.get(s).owner == o).size()

  def capped(o: Owner): bool =
    resCount >= GLOBAL_CAP or (o != Page and ownerCount(o) >= PER_OWNER_CAP)

  /// Retirements on their way to the reaper: retired slots, which are on
  /// the retire stack or being destroyed, so the reaper frees each one and
  /// wakes the jobs waiting at the cap. A dropped slot its owner has yet to
  /// publish is not counted: its owner may never publish it (an answer
  /// moves it, the page holds its batch open), so nothing would wake a
  /// job that waited for it.
  def retiredOf(o: Owner): bool = SLOTS.exists(s => slot.get(s).state == Retired and slot.get(s).owner == o)
  def anyRetired: bool = SLOTS.exists(s => slot.get(s).state == Retired)

  /// The caps `o` is at each have a retirement on its way that frees room
  /// under them: any retired slot for the global cap, one of `o`'s own for
  /// its per-owner cap (another owner's retirement never lowers it).
  def pendingFor(o: Owner): bool = and {
    resCount >= GLOBAL_CAP implies anyRetired,
    (o != Page and ownerCount(o) >= PER_OWNER_CAP) implies retiredOf(o),
  }

  /// An attempt's dropped slots it has yet to publish.
  def unpublishedOf(a: int): bool =
    SLOTS.exists(s => slot.get(s).owner == Att(a) and slot.get(s).state == Live and slot.get(s).dropped)

  def usableFree(s: int): bool = slot.get(s).state == Free and slot.get(s).gen < GEN_MAX

  def minFree(excl: Set[int]): int =
    SLOTS.fold(0, (b, s) => if (usableFree(s) and not(s.in(excl)) and (b == 0 or s < b)) s else b)

  def attActive(a: int): bool =
    attPhase.get(a) == Running and not(a.in(capWaiting))

  def pageLiveBox(s: int): bool =
    slot.get(s).owner == Page and slot.get(s).state == Live and slot.get(s).boxLive

  // =========================================================================
  // 4. Actions
  // =========================================================================

  action init: bool = all {
    slot' = SLOTS.mapBy(_ => { state: Free, gen: 1, owner: NoOwner, res: 0, boxLive: false, dropped: false }),
    retireStack' = List(),
    reaping' = Set(),
    batchOpen' = false,
    batchRefs' = Set(),
    attLedger' = ATTS.mapBy(_ => Set()),
    reqLedger' = REQS.mapBy(_ => Set()),
    capWaiting' = Set(),
    attPhase' = ATTS.mapBy(_ => NotStarted),
    reqPhase' = REQS.mapBy(_ => Idle),
    tokens' = Set(),
    nextRes' = 1,
    resHolder' = RES_IDS.mapBy(_ => NoOwner),
    destroyCount' = RES_IDS.mapBy(_ => 0),
    badUse' = false,
    stopHitOther' = false,
    lastAction' = "init",
  }

  action keepQueues: bool = all {
    retireStack' = retireStack, reaping' = reaping,
    batchOpen' = batchOpen, batchRefs' = batchRefs,
  }

  action keepOwners: bool = all {
    attLedger' = attLedger, reqLedger' = reqLedger,
    capWaiting' = capWaiting, attPhase' = attPhase, reqPhase' = reqPhase,
  }

  action keepGhosts: bool = all {
    tokens' = tokens, nextRes' = nextRes, resHolder' = resHolder,
    destroyCount' = destroyCount, badUse' = badUse, stopHitOther' = stopHitOther,
  }

  // --- 4a. Minting and caps (points 4, 7) -----------------------------------

  /// Open a resource into free slot `s` for `o` (the page inside a batch, or
  /// a running attempt), under the global and per-owner caps.
  action mint(o: Owner, s: int): bool = all {
    match o {
      | Page => batchOpen
      | Att(a) => attActive(a)
      | _ => false
    },
    usableFree(s),
    not(capped(o)),
    nextRes <= MAX_RES,
    val g = slot.get(s).gen
    all {
      slot' = slot.put(s, { state: Live, gen: g, owner: o, res: nextRes, boxLive: true, dropped: false }),
      tokens' = tokens.union(Set({ slot: s, gen: g, res: nextRes, holder: o })),
      resHolder' = resHolder.put(nextRes, o),
      attLedger' = match o {
        | Att(a) => attLedger.put(a, attLedger.get(a).union(Set({ slot: s, gen: g })))
        | _ => attLedger
      },
    },
    nextRes' = nextRes + 1,
    keepQueues,
    reqLedger' = reqLedger, capWaiting' = capWaiting,
    attPhase' = attPhase, reqPhase' = reqPhase,
    destroyCount' = destroyCount, badUse' = badUse, stopHitOther' = stopHitOther,
    lastAction' = "mint",
  }

  /// At a cap with retirements pending, the opening job waits (W's
  /// primitive) instead of failing. It publishes its own drops first (the
  /// open names no handle, so nothing can still need them), so its own
  /// dropped boxes count as retirements. The page, which cannot wait, and a
  /// job with nothing on its way get a typed refusal: no state change, so
  /// no action.
  action waitAtCap(a: int): bool = all {
    attActive(a),
    capped(Att(a)),
    not(unpublishedOf(a)),
    pendingFor(Att(a)),
    capWaiting' = capWaiting.union(Set(a)),
    slot' = slot, keepQueues, keepGhosts,
    attLedger' = attLedger, reqLedger' = reqLedger,
    attPhase' = attPhase, reqPhase' = reqPhase,
    lastAction' = "waitAtCap",
  }

  // --- 4b. Dropping (points 3, 5, 6) ----------------------------------------

  /// `roc_dealloc` of a live attempt-owned box on its worker fiber: one
  /// compare-and-swap, inside the dealloc guard, marks the slot dropped.
  /// The slot stays live (and counts against the caps) until published.
  action retireMark(a: int, s: int): bool = all {
    attActive(a),
    slot.get(s).owner == Att(a),
    slot.get(s).state == Live,
    slot.get(s).boxLive,
    slot' = slot.put(s, { ...slot.get(s), boxLive: false, dropped: true }),
    keepQueues, keepGhosts, keepOwners,
    lastAction' = "retireMark",
  }

  /// The attempt publishes a drop (at its next hosted effect, or once its
  /// answer has been read): retire the slot and push it on the retire
  /// stack, waking the reaper if it was empty.
  action retirePush(a: int, s: int): bool = all {
    attActive(a),
    slot.get(s).owner == Att(a),
    slot.get(s).state == Live,
    slot.get(s).dropped,
    slot' = slot.put(s, { ...slot.get(s), state: Retired, dropped: false }),
    retireStack' = retireStack.append(s),
    reaping' = reaping, batchOpen' = batchOpen, batchRefs' = batchRefs,
    keepGhosts, keepOwners,
    lastAction' = "retirePush",
  }

  /// `roc_dealloc` of a moved attempt-owned box: only the slot is released.
  action dropMovedBox(a: int, s: int): bool = all {
    attActive(a),
    slot.get(s).owner == Att(a),
    slot.get(s).state == Moved,
    slot.get(s).boxLive,
    slot' = slot.put(s, freedRec(slot.get(s))),
    keepQueues, keepGhosts, keepOwners,
    lastAction' = "dropMovedBox",
  }

  /// `roc_dealloc` of a page box on the engine thread: mark it dropped. It
  /// is published when the batch has been applied.
  action pageDrop(s: int): bool = all {
    batchOpen,
    slot.get(s).owner == Page,
    slot.get(s).boxLive,
    slot.get(s).state == Live or slot.get(s).state == Moved,
    slot' = slot.put(s, { ...slot.get(s), boxLive: false, dropped: true }),
    keepQueues, keepGhosts, keepOwners,
    lastAction' = "pageDrop",
  }

  /// The engine starts applying a batch: the tokens it names (those of boxes
  /// the page still holds) must stay valid until it ends. A box the page
  /// dropped in an earlier batch can no longer be named; its token, if Roc
  /// kept a copy, fails the generation check.
  action batchBegin: bool = all {
    not(batchOpen),
    batchOpen' = true,
    batchRefs' = SLOTS.filter(s => slot.get(s).owner == Page and slot.get(s).boxLive)
      .map(s => { slot: s, gen: slot.get(s).gen }),
    slot' = slot, retireStack' = retireStack, reaping' = reaping,
    keepGhosts, keepOwners,
    lastAction' = "batchBegin",
  }

  /// The batch has been applied: publish the page's retirements to the
  /// reaper and release the slots of dead (moved) page boxes.
  action batchEnd: bool = all {
    batchOpen,
    val res = SLOTS.fold({ slots: slot, pushed: retireStack }, (acc, s) => {
      val rec = acc.slots.get(s)
      if (rec.owner != Page or not(rec.dropped)) acc
      else if (rec.state == Live)
        { slots: acc.slots.put(s, { ...rec, state: Retired, dropped: false }), pushed: acc.pushed.append(s) }
      else if (rec.state == Moved) { ...acc, slots: acc.slots.put(s, freedRec(rec)) }
      else acc
    })
    all {
      slot' = res.slots,
      retireStack' = res.pushed,
    },
    batchOpen' = false,
    batchRefs' = Set(),
    reaping' = reaping,
    keepGhosts, keepOwners,
    lastAction' = "batchEnd",
  }

  // --- 4c. The reaper (point 5) ---------------------------------------------

  /// The reaper takes a slot off the retire stack.
  action reaperPop: bool = all {
    retireStack.length() > 0,
    reaping' = reaping.union(Set(retireStack.head())),
    retireStack' = retireStack.tail(),
    slot' = slot, batchOpen' = batchOpen, batchRefs' = batchRefs,
    keepGhosts, keepOwners,
    lastAction' = "reaperPop",
  }

  /// The reaper runs the destructor, frees the slot with its generation
  /// bumped, and wakes every job waiting at the cap.
  action reaperDestroy(s: int): bool = all {
    s.in(reaping),
    val r = slot.get(s).res
    all {
      destroyCount' = destroyCount.put(r, destroyCount.get(r) + 1),
      resHolder' = resHolder.put(r, NoOwner),
    },
    slot' = slot.put(s, freedRec(slot.get(s))),
    reaping' = reaping.exclude(Set(s)),
    capWaiting' = Set(),
    retireStack' = retireStack, batchOpen' = batchOpen, batchRefs' = batchRefs,
    tokens' = tokens, nextRes' = nextRes, badUse' = badUse, stopHitOther' = stopHitOther,
    attLedger' = attLedger, reqLedger' = reqLedger,
    attPhase' = attPhase, reqPhase' = reqPhase,
    lastAction' = "reaperDestroy",
  }

  // --- 4d. Crossing (point 9) -----------------------------------------------

  /// Submit request `r` carrying page handles `l`, in one step with the
  /// scheduler's admission check (`accepted`). Each moves to a fresh slot
  /// owned by the request; the page's slot is `Moved` for good. The same
  /// handle twice, a dead handle, a refused admission or no room refuses the
  /// whole request and moves nothing.
  action submit(r: int, l: List[int], accepted: bool): bool = all {
    batchOpen,
    reqPhase.get(r) == Idle,
    val distinct = l.length() < 2 or l[0] != l[1]
    val n1 = minFree(Set())
    val n2 = minFree(Set(n1))
    val room = (l.length() == 0) or (l.length() == 1 and n1 != 0) or (l.length() == 2 and n2 != 0)
    val ok = and {
      accepted,
      distinct,
      l.foldl(true, (acc, s) => acc and pageLiveBox(s)),
      room,
      ownerCount(Req(r)) + l.length() <= PER_OWNER_CAP,
    }
    val fresh = if (l.length() == 2) List(n1, n2) else if (l.length() == 1) List(n1) else List()
    val moved = l.indices().fold({ slots: slot, toks: tokens, holders: resHolder, ledger: Set() }, (acc, i) => {
      val old = acc.slots.get(l[i])
      val n = fresh[i]
      val g = acc.slots.get(n).gen
      {
        slots: acc.slots
          .put(n, { state: Live, gen: g, owner: Req(r), res: old.res, boxLive: true, dropped: false })
          .put(l[i], { ...old, state: Moved, res: 0 }),
        toks: acc.toks.union(Set({ slot: n, gen: g, res: old.res, holder: Req(r) })),
        holders: acc.holders.put(old.res, Req(r)),
        ledger: acc.ledger.union(Set({ slot: n, gen: g })),
      }
    })
    if (ok) all {
      slot' = moved.slots,
      tokens' = moved.toks,
      resHolder' = moved.holders,
      reqLedger' = reqLedger.put(r, moved.ledger),
      reqPhase' = reqPhase.put(r, Queued),
      lastAction' = "submit",
    } else all {
      slot' = slot,
      tokens' = tokens,
      resHolder' = resHolder,
      reqLedger' = reqLedger,
      reqPhase' = reqPhase,
      lastAction' = "submitRefused",
    },
    keepQueues,
    attLedger' = attLedger, capWaiting' = capWaiting, attPhase' = attPhase,
    nextRes' = nextRes, destroyCount' = destroyCount, badUse' = badUse, stopHitOther' = stopHitOther,
  }

  /// An attempt of a queued request starts.
  action startAttempt(a: int): bool = all {
    attPhase.get(a) == NotStarted,
    reqPhase.get(ATT_REQ.get(a)) == Queued,
    ATT_PREV.get(a) == 0 or attPhase.get(ATT_PREV.get(a)) == Ended,
    attPhase' = attPhase.put(a, Running),
    reqPhase' = reqPhase.put(ATT_REQ.get(a), Active),
    slot' = slot, keepQueues, keepGhosts,
    attLedger' = attLedger, reqLedger' = reqLedger, capWaiting' = capWaiting,
    lastAction' = "startAttempt",
  }

  /// The attempt returns handle `s` in its answer: the resource moves to a
  /// fresh page-owned slot, so the page receives a new handle. Roc may
  /// already have freed the box (it frees a returned value's boxes before
  /// the host reads the answer): the drop is not yet published, so the
  /// slot is still live (the answer rule).
  action answer(a: int, s: int): bool = all {
    attActive(a),
    slot.get(s).owner == Att(a),
    slot.get(s).state == Live,
    val n = minFree(Set())
    val old = slot.get(s)
    val g = slot.get(n).gen
    all {
      n != 0,
      slot' = slot
        .put(n, { state: Live, gen: g, owner: Page, res: old.res, boxLive: true, dropped: false })
        .put(s, { ...old, state: Moved, res: 0, dropped: false }),
      tokens' = tokens.union(Set({ slot: n, gen: g, res: old.res, holder: Page })),
      resHolder' = resHolder.put(old.res, Page),
    },
    keepQueues, keepOwners,
    nextRes' = nextRes, destroyCount' = destroyCount, badUse' = badUse, stopHitOther' = stopHitOther,
    lastAction' = "answer",
  }

  /// A hosted call (or a page request) names token `t`. It succeeds only if
  /// the slot is live at the token's generation and owned by the token's
  /// holder; otherwise it answers a typed error. `badUse` records a success
  /// on a resource the holder does not legitimately hold.
  action useToken(t: Tok, who: Owner): bool = all {
    t.in(tokens),
    match who {
      | Page => batchOpen and t.holder == Page
      | Att(a) => attActive(a) and (t.holder == Att(a) or t.holder == Req(ATT_REQ.get(a)))
      | _ => false
    },
    val rec = slot.get(t.slot)
    val ok = rec.gen == t.gen and rec.state == Live and rec.owner == t.holder
    badUse' = (badUse or (ok and (rec.res != t.res or resHolder.get(t.res) != t.holder))),
    slot' = slot, keepQueues, keepOwners,
    tokens' = tokens, nextRes' = nextRes, resHolder' = resHolder,
    destroyCount' = destroyCount, stopHitOther' = stopHitOther,
    lastAction' = "useToken",
  }

  // --- 4e. Attempts and requests ending (point 8) ---------------------------

  /// An attempt ends: stopped (cancel, timeout), finished, or crashed. Its own
  /// handles, and its request's, are retired, including any whose drop it
  /// had not yet published. A drop is one step, so a stop may land between
  /// any two actions of the attempt.
  action endAttempt(a: int, name: str): bool = all {
    attPhase.get(a) == Running,
    val r = ATT_REQ.get(a)
    val one = retireLedger(slot, attLedger.get(a), Att(a))
    val two = retireLedger(one.slots, reqLedger.get(r), Req(r))
    all {
      slot' = two.slots,
      retireStack' = retireStack.concat(one.pushed).concat(two.pushed),
      stopHitOther' = (stopHitOther or one.hitOther or two.hitOther),
      reqPhase' = reqPhase.put(r, Done),
      reqLedger' = reqLedger.put(r, Set()),
    },
    attPhase' = attPhase.put(a, Ended),
    attLedger' = attLedger.put(a, Set()),
    capWaiting' = capWaiting.exclude(Set(a)),
    reaping' = reaping, batchOpen' = batchOpen, batchRefs' = batchRefs,
    tokens' = tokens, nextRes' = nextRes, resHolder' = resHolder,
    destroyCount' = destroyCount, badUse' = badUse,
    lastAction' = name,
  }

  action stopAttempt(a: int): bool = endAttempt(a, "stopAttempt")

  /// A normal finish happens only while the job runs (not parked at a cap).
  action finishAttempt(a: int): bool = all { not(a.in(capWaiting)), endAttempt(a, "finishAttempt") }

  /// An unmarked attempt evicted for memory: its own handles are retired, the
  /// request's are kept for the next attempt.
  action evictRequeue(a: int): bool = all {
    attPhase.get(a) == Running,
    ATTS.exists(b => ATT_PREV.get(b) == a),
    val one = retireLedger(slot, attLedger.get(a), Att(a))
    all {
      slot' = one.slots,
      retireStack' = retireStack.concat(one.pushed),
      stopHitOther' = (stopHitOther or one.hitOther),
    },
    attPhase' = attPhase.put(a, Ended),
    attLedger' = attLedger.put(a, Set()),
    reqPhase' = reqPhase.put(ATT_REQ.get(a), Queued),
    capWaiting' = capWaiting.exclude(Set(a)),
    reqLedger' = reqLedger,
    reaping' = reaping, batchOpen' = batchOpen, batchRefs' = batchRefs,
    tokens' = tokens, nextRes' = nextRes, resHolder' = resHolder,
    destroyCount' = destroyCount, badUse' = badUse,
    lastAction' = "evictRequeue",
  }

  /// A request cancelled while queued is a stopped job (D6): the page gave
  /// its handles away, so they are destroyed.
  action endRequest(r: int): bool = all {
    reqPhase.get(r) == Queued,
    ATTS.forall(a => ATT_REQ.get(a) != r or attPhase.get(a) != Running),
    val two = retireLedger(slot, reqLedger.get(r), Req(r))
    all {
      slot' = two.slots,
      retireStack' = retireStack.concat(two.pushed),
      stopHitOther' = (stopHitOther or two.hitOther),
    },
    reqPhase' = reqPhase.put(r, Done),
    reqLedger' = reqLedger.put(r, Set()),
    attLedger' = attLedger, capWaiting' = capWaiting, attPhase' = attPhase,
    reaping' = reaping, batchOpen' = batchOpen, batchRefs' = batchRefs,
    tokens' = tokens, nextRes' = nextRes, resHolder' = resHolder,
    destroyCount' = destroyCount, badUse' = badUse,
    lastAction' = "endRequest",
  }

  // --- 4f. Step ---------------------------------------------------------------

  action pageStep: bool = {
    nondet s = SLOTS.oneOf()
    nondet s2 = SLOTS.oneOf()
    nondet r = REQS.oneOf()
    nondet n = Set(0, 1, 2).oneOf()
    nondet accepted = Set(true, false).oneOf()
    any {
      batchBegin,
      batchEnd,
      mint(Page, s),
      pageDrop(s),
      submit(r, if (n == 0) List() else if (n == 1) List(s) else List(s, s2), accepted),
      endRequest(r),
    }
  }

  action jobStep: bool = {
    nondet a = ATTS.oneOf()
    nondet s = SLOTS.oneOf()
    any {
      startAttempt(a),
      mint(Att(a), s),
      waitAtCap(a),
      retireMark(a, s),
      retirePush(a, s),
      dropMovedBox(a, s),
      answer(a, s),
      stopAttempt(a),
      finishAttempt(a),
      evictRequeue(a),
    }
  }

  action reaperStep: bool = any {
    reaperPop,
    { nondet s = SLOTS.oneOf(); reaperDestroy(s) },
  }

  action useStep: bool = all {
    tokens.size() > 0,
    nondet t = tokens.oneOf()
    nondet a = ATTS.oneOf()
    nondet pageSide = Set(true, false).oneOf()
    useToken(t, if (pageSide) Page else Att(a)),
  }

  action step: bool = any {
    pageStep,
    jobStep,
    reaperStep,
    useStep,
  }

  // =========================================================================
  // 5. Safety Invariants
  // =========================================================================

  /// Every resource is destroyed at most once, and a destroyed resource is in
  /// no slot.
  val invDestroyedOnce: bool = RES_IDS.forall(r => and {
    destroyCount.get(r) <= 1,
    destroyCount.get(r) == 1 implies SLOTS.forall(s => slot.get(s).res != r),
  })

  /// No use of a moved, retired, freed or reused slot ever succeeds.
  val invNoUseAfterMove: bool = not(badUse)
  val invStaleTokenRefused: bool = not(badUse)

  /// A stop retires only its own slots: the generation check alone keeps a
  /// slot the job dropped earlier, now reused by another job, alive.
  val invStopNeverTouchesReusedSlot: bool = not(stopHitOther)

  /// A retired slot is always on its way to the reaper: on the stack or
  /// being destroyed. A dropped slot not yet published is still live or
  /// moved, and its owner publishes it: the page at the batch's end, or a
  /// running attempt, which holds it in its ledger.
  val invNeverHalfRetired: bool = SLOTS.forall(s => and {
    slot.get(s).state == Retired implies (listHas(retireStack, s) or s.in(reaping)),
    slot.get(s).dropped implies (slot.get(s).state == Live or slot.get(s).state == Moved),
    (slot.get(s).dropped and slot.get(s).state == Live) implies (match slot.get(s).owner {
      | Page => true
      | Att(a) => attPhase.get(a) == Running and attLedger.get(a).contains({ slot: s, gen: slot.get(s).gen })
      | _ => false
    }),
  })

  /// While a batch is applied, no slot its tokens name is freed or reused.
  val invBatchRule: bool = batchOpen implies batchRefs.forall(ref =>
    slot.get(ref.slot).gen == ref.gen and slot.get(ref.slot).state != Free
  )

  /// Caps count live plus retired resources.
  val invCapCountsLiveAndRetired: bool = and {
    resCount <= GLOBAL_CAP,
    REQS.forall(r => ownerCount(Req(r)) <= PER_OWNER_CAP),
    ATTS.forall(a => ownerCount(Att(a)) <= PER_OWNER_CAP),
  }

  /// A moved or free slot holds no resource; a live or retired one does.
  val invMovedHoldsNoResource: bool = SLOTS.forall(s => and {
    slot.get(s).state == Moved implies slot.get(s).res == 0,
    slot.get(s).state == Free implies (slot.get(s).res == 0 and not(slot.get(s).boxLive)),
    holdsResource(slot.get(s).state) implies slot.get(s).res != 0,
  })

  /// An exclusive resource sits in one slot, with one legitimate holder.
  val invExclusiveOneHolder: bool = RES_IDS.forall(r => and {
    SLOTS.filter(s => slot.get(s).res == r).size() <= 1,
    SLOTS.forall(s => (slot.get(s).res == r and slot.get(s).state == Live) implies resHolder.get(r) == slot.get(s).owner),
  })

  /// A job waiting at the cap has a retirement on its way to the reaper
  /// under every cap it is at, so the reaper's free wakes it: no lost wake.
  val invCapWaitHasRetirement: bool = capWaiting.forall(a => pendingFor(Att(a)))

  /// Once every request is over, nothing is in flight to the reaper and no
  /// retire is half done, every resource is destroyed or held live by the
  /// page.
  val invNoLeakAtQuiescence: bool = {
    val quiet = and {
      REQS.forall(r => reqPhase.get(r) == Idle or reqPhase.get(r) == Done),
      ATTS.forall(a => attPhase.get(a) != Running),
      retireStack.length() == 0,
      reaping.size() == 0,
      SLOTS.forall(s => not(slot.get(s).dropped)),
    }
    quiet implies RES_IDS.forall(r =>
      r >= nextRes
      or destroyCount.get(r) == 1
      or SLOTS.exists(s => slot.get(s).res == r and slot.get(s).owner == Page and slot.get(s).state == Live)
    )
  }

  val allInvariants: bool = and {
    invDestroyedOnce,
    invNoUseAfterMove,
    invStaleTokenRefused,
    invStopNeverTouchesReusedSlot,
    invNeverHalfRetired,
    invBatchRule,
    invCapCountsLiveAndRetired,
    invMovedHoldsNoResource,
    invExclusiveOneHolder,
    invCapWaitHasRetirement,
    invNoLeakAtQuiescence,
  }

  // =========================================================================
  // 6. Witness Tests
  // =========================================================================

  /// A page drop destroys exactly once, after the batch has been applied.
  run pageDropDestroysOnceAfterBatchTest =
    init
      .then(batchBegin)
      .then(mint(Page, 1))
      .then(pageDrop(1))
      .expect(slot.get(1).state == Live and slot.get(1).dropped and retireStack.length() == 0 and allInvariants)
      .then(batchEnd)
      .then(reaperPop)
      .then(reaperDestroy(1))
      .expect(destroyCount.get(1) == 1 and slot.get(1).state == Free and slot.get(1).gen == 2 and allInvariants)

  /// A handle dropped inside a running job is released before the job ends.
  run jobDropReleasedBeforeEndTest =
    init
      .then(batchBegin)
      .then(submit(2, List(), true))
      .then(batchEnd)
      .then(startAttempt(3))
      .then(mint(Att(3), 1))
      .then(retireMark(3, 1))
      .expect(slot.get(1).dropped and slot.get(1).state == Live and allInvariants)
      .then(retirePush(3, 1))
      .then(reaperPop)
      .then(reaperDestroy(1))
      .expect(attPhase.get(3) == Running and destroyCount.get(1) == 1 and allInvariants)

  /// A stop between a drop and its publication retires the slot once.
  run stopAfterDropRetiresOnceTest =
    init
      .then(batchBegin)
      .then(submit(2, List(), true))
      .then(startAttempt(3))
      .then(mint(Att(3), 1))
      .then(retireMark(3, 1))
      .then(stopAttempt(3))
      .expect(slot.get(1).state == Retired and not(slot.get(1).dropped) and allInvariants)
      .then(reaperPop)
      .then(reaperDestroy(1))
      .expect(destroyCount.get(1) == 1 and allInvariants)

  /// The answer rule: Roc frees the box of a handle it returns before the
  /// host reads the answer; the drop is unpublished, so the answer still
  /// moves the live resource to the page.
  run answerAfterDropTest =
    init
      .then(batchBegin)
      .then(submit(2, List(), true))
      .then(startAttempt(3))
      .then(mint(Att(3), 1))
      .then(retireMark(3, 1))
      .then(answer(3, 1))
      .expect(slot.get(2).owner == Page and slot.get(2).res == 1 and slot.get(1).state == Moved and allInvariants)
      .then(finishAttempt(3))
      .expect(slot.get(1).state == Free and slot.get(2).state == Live and destroyCount.get(1) == 0 and allInvariants)

  /// At the cap with a retirement pending, an open waits and then succeeds.
  run capWaitThenOpenSucceedsTest =
    init
      .then(batchBegin)
      .then(submit(2, List(), true))
      .then(startAttempt(3))
      .then(mint(Att(3), 1))
      .then(mint(Att(3), 2))
      .then(retireMark(3, 1))
      .then(retirePush(3, 1))
      .expect(capped(Att(3)) and allInvariants)
      .then(waitAtCap(3))
      .then(reaperPop)
      .then(reaperDestroy(1))
      .expect(not(3.in(capWaiting)) and allInvariants)
      .then(mint(Att(3), 3))
      .expect(slot.get(3).state == Live and allInvariants)

  /// A job at its own cap waits only for its own retirements: another
  /// owner's frees no room under its cap, so the open is refused instead.
  /// And it publishes its own drops before it may wait.
  run capWaitOnlyForOwnRetirementTest =
    init
      .then(batchBegin)
      .then(mint(Page, 4))
      .then(submit(2, List(), true))
      .then(startAttempt(3))
      .then(mint(Att(3), 1))
      .then(mint(Att(3), 2))
      .then(pageDrop(4))
      .then(batchEnd)
      // Only the page's retirement is on its way: `waitAtCap` is disabled.
      .expect(slot.get(4).state == Retired and capped(Att(3)) and not(pendingFor(Att(3))))
      .then(retireMark(3, 1))
      // Its own drop, unpublished, does not count, and it must publish first.
      .expect(unpublishedOf(3) and not(pendingFor(Att(3))))
      .then(retirePush(3, 1))
      .expect(not(unpublishedOf(3)) and pendingFor(Att(3)))
      .then(waitAtCap(3))
      .expect(3.in(capWaiting) and allInvariants)

  /// Stopping a job that holds handles leaves the live count at zero.
  run stopRetiresEverythingTest =
    init
      .then(batchBegin)
      .then(submit(2, List(), true))
      .then(startAttempt(3))
      .then(mint(Att(3), 1))
      .then(mint(Att(3), 2))
      .then(stopAttempt(3))
      .then(reaperPop)
      .then(reaperPop)
      .then(reaperDestroy(1))
      .then(reaperDestroy(2))
      .expect(resCount == 0 and destroyCount.get(1) == 1 and destroyCount.get(2) == 1 and allInvariants)

  /// Job A drops a handle; job B reuses the slot; A is stopped: B's survives.
  run reusedSlotSurvivesStopTest =
    init
      .then(batchBegin)
      .then(submit(1, List(), true))
      .then(submit(2, List(), true))
      .then(startAttempt(3))
      .then(mint(Att(3), 1))
      .then(retireMark(3, 1))
      .then(retirePush(3, 1))
      .then(reaperPop)
      .then(reaperDestroy(1))
      .then(startAttempt(1))
      .then(mint(Att(1), 1))
      .then(stopAttempt(3))
      .expect(slot.get(1).state == Live and slot.get(1).owner == Att(1) and allInvariants)

  /// A sent handle is dead on the page for good; the handle the answer
  /// returns is new, and dropping the old one afterwards does not disturb it.
  run sentHandleDeadOnPageAnswerIsNewTest =
    init
      .then(batchBegin)
      .then(mint(Page, 1))
      .then(submit(1, List(1), true))
      .expect(slot.get(1).state == Moved and slot.get(2).owner == Req(1) and allInvariants)
      .then(useToken({ slot: 1, gen: 1, res: 1, holder: Page }, Page))
      .then(batchEnd)
      .then(startAttempt(1))
      .then(mint(Att(1), 3))
      .then(answer(1, 3))
      .expect(slot.get(4).owner == Page and slot.get(4).res == 2 and allInvariants)
      .then(finishAttempt(1))
      .then(batchBegin)
      .then(pageDrop(1))
      .then(batchEnd)
      .expect(slot.get(1).state == Free and slot.get(4).state == Live and destroyCount.get(2) == 0 and allInvariants)

  /// The same handle twice is refused, and a request the scheduler refuses
  /// moves nothing: the page's handle still works.
  run duplicateOrRefusedMovesNothingTest =
    init
      .then(batchBegin)
      .then(mint(Page, 1))
      .then(submit(1, List(1, 1), true))
      .expect(lastAction == "submitRefused" and slot.get(1).state == Live and slot.get(1).owner == Page and allInvariants)
      .then(submit(1, List(1), false))
      .expect(lastAction == "submitRefused" and slot.get(1).state == Live and reqPhase.get(1) == Idle and allInvariants)

  /// A request cancelled while queued destroys what it carried.
  run cancelledWhileQueuedDestroysTest =
    init
      .then(batchBegin)
      .then(mint(Page, 1))
      .then(submit(1, List(1), true))
      .then(endRequest(1))
      .then(reaperPop)
      .then(reaperDestroy(2))
      .expect(destroyCount.get(1) == 1 and reqPhase.get(1) == Done and allInvariants)

  /// An evicted, unmarked attempt keeps its request's handles for the re-run.
  run evictKeepsRequestHandlesTest =
    init
      .then(batchBegin)
      .then(mint(Page, 1))
      .then(submit(1, List(1), true))
      .then(startAttempt(1))
      .then(mint(Att(1), 3))
      .then(evictRequeue(1))
      .expect(slot.get(2).state == Live and slot.get(3).state == Retired and allInvariants)
      .then(startAttempt(2))
      .then(useToken({ slot: 2, gen: 1, res: 1, holder: Req(1) }, Att(2)))
      .expect(not(badUse) and allInvariants)
}
