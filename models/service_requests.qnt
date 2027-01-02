// Requests in host/src/effects.rs and TurnQueue, protocol 28.
// External producers post in FIFO order. The main actor accepts a frame
// into TurnQueue while it is applying a batch, and a turn drains that queue.
module service_requests_machine {
  const SITES: int
  const POSTED_BOUND: int

  // A site of the app asks for one request at a time, and `id` is the latest.
  // Every request has a larger id than all before it, so none comes again.
  // A slot is vacant (0), in flight (1), or closed (2). Kinds 1 and 8 stand for
  // an HTTP request and a worker task whose sites listen to their progress, and
  // kind 4 is a subscription.
  type Slot = { phase: int, id: int, kind: int }
  type Frame = { site: int, id: int, kind: int, serial: int,
    terminal: bool, tag: int, nhandles: int }
  type State = {
    slots: List[Slot], lastId: int, serial: int, closed: bool,
    posted: List[Frame], samples: List[Frame], queued: List[Frame], held: int,
    ledger: List[{ number: int, id: int, kind: int, denied: bool }],
    log: List[Frame], cancelled: List[(int, int)], teardownAt: int,
  }
  var state: State

  pure val kinds = Set(1, 2, 3, 4, 8, 13)
  val sites = 1.to(SITES)
  pure def progresses(kind: int): bool = kind == 1 or kind == 8
  pure def updates(kind: int): bool = progresses(kind) or kind == 4
  pure def slot(s: State, site: int): Slot = s.slots[site - 1]
  pure def active(s: State, site: int): bool = slot(s, site).phase == 1
  pure def current(s: State, f: Frame): bool =
    not(s.closed) and active(s, f.site) and slot(s, f.site).id == f.id
  pure def belongs(f: Frame, id: int): bool = f.id == id
  pure def keep(fs: List[Frame], pred: (Frame) => bool): List[Frame] =
    fs.foldl(List(), (out, f) => if (pred(f)) out.append(f) else out)
  pure def every(fs: List[Frame], pred: (Frame) => bool): bool =
    fs.indices().forall(i => pred(fs[i]))
  pure def handles(fs: List[Frame]): int = fs.foldl(0, (count, f) => count + f.nhandles)

  action init = state' = {
    slots: 0.range(SITES).foldl(List(), (slots, _) => slots.append({ phase: 0, id: 0, kind: 0 })),
    lastId: 0, serial: 0, closed: false, posted: List(), samples: List(), queued: List(),
    held: 0, ledger: List(), log: List(), cancelled: List(), teardownAt: -1
  }

  // In a spec, every holdable request has one ordinal, whether it was
  // denied or admitted. Commands and real worker jobs take no number.
  pure def numbered(kind: int): bool = kind == 1 or kind == 3 or kind == 4
  pure def start(s: State, site: int, kind: int, denied: bool): State = {
    ...s, lastId: s.lastId + 1,
    ledger: if (numbered(kind)) s.ledger.append({
      number: s.ledger.length() + 1, id: s.lastId + 1, kind: kind, denied: denied
    }) else s.ledger,
    slots: s.slots.replaceAt(site - 1, { phase: 1, id: s.lastId + 1, kind: kind })
  }
  action effect(site, kind) = all {
    not(state.closed) and not(active(state, site)),
    state' = start(state, site, kind, false),
  }

  // A refusal posts a final answer for exactly this request.
  // No transfer exists for this request, so it cannot post progress.
  action deny(site, kind) = all {
    kind == 1 and not(state.closed) and not(active(state, site)),
    state.posted.length() < POSTED_BOUND,
    val begun = start(state, site, kind, true)
    val f = { site: site, id: begun.lastId, kind: kind, serial: state.serial + 1,
      terminal: true, tag: 253, nhandles: 0 }
    state' = { ...begun, serial: f.serial, posted: state.posted.append(f) },
  }
  pure def awaitingDenial(s: State, id: int): bool =
    not(every(s.posted.concat(s.queued), f => f.id != id or f.tag != 253))

  pure def close(s: State, site: int): State = {
    val old = slot(s, site)
    val dropped = keep(s.queued, f => belongs(f, old.id))
    {
      ...s, slots: s.slots.replaceAt(site - 1, { ...old, phase: 2 }),
      queued: keep(s.queued, f => not(belongs(f, old.id))),
      samples: keep(s.samples, f => not(belongs(f, old.id))),
      held: s.held - handles(dropped)
    }
  }
  pure def cancel(s: State, site: int): State =
    if (active(s, site)) {
      ...close(s, site),
      cancelled: s.cancelled.append((slot(s, site).id, s.log.length()))
    } else s
  action cancelEffect(site) = state' = cancel(state, site)

  action teardownEffects = all {
    not(state.closed),
    val ended = 0.range(SITES).foldl(state, (s, i) => cancel(s, i + 1))
    state' = { ...ended, closed: true, teardownAt: state.log.length() },
  }

  def frame(site: int, terminal: bool, tag: int, nhandles: int): Frame = {
    site: site, id: slot(state, site).id, kind: slot(state, site).kind,
    serial: state.serial + 1, terminal: terminal, tag: tag, nhandles: nhandles
  }
  pure def enqueue(s: State, f: Frame): State =
    if (current(s, f)) {
      ...s, queued: s.queued.append(f), held: s.held + f.nhandles
    } else s

  action emit(f) = state' = enqueue({ ...state, serial: f.serial }, f)
  action post(f) = all {
    state.posted.length() < POSTED_BOUND,
    state' = { ...state, serial: f.serial, posted: state.posted.append(f) },
  }
  pure def unsample(s: State, id: int): State = {
    ...s, samples: keep(s.samples, f => not(belongs(f, id)))
  }

  // The last answer brings the report that waits, and comes after it.
  pure def enqueueLast(s: State, f: Frame): State =
    enqueue(keep(s.samples, g => belongs(g, f.id)).foldl(unsample(s, f.id), enqueue), f)

  pure def receiveFrame(s: State, f: Frame): State =
    if (f.tag == 26 and current(s, f)) {
      val replaced = unsample(s, f.id)
      { ...replaced, samples: replaced.samples.append(f) }
    } else if (f.terminal) enqueueLast(s, f)
    else enqueue(s, f)

  action receive(tag) = all {
    state.posted.length() > 0,
    {
      val f = state.posted[0]
      all {
        f.tag == tag,
        state' = receiveFrame({ ...state, posted: state.posted.tail() }, f),
      }
    },
  }

  action fire(site) = {
    val kind = slot(state, site).kind
    all {
      active(state, site) and (kind == 3 or kind == 4),
      emit(frame(site, kind == 3, 5, 0)),
    }
  }
  action expireHttp(site) = all {
    active(state, site) and slot(state, site).kind == 1,
    not(awaitingDenial(state, slot(state, site).id)),
    val f = frame(site, true, 7, 0)
    state' = enqueueLast({ ...state, serial: f.serial }, f),
  }
  action deliverHandles(site, terminal, nhandles) = all {
    active(state, site) and (terminal or updates(slot(state, site).kind)),
    not(awaitingDenial(state, slot(state, site).id)),
    every(state.posted.concat(state.samples), f => f.id != slot(state, site).id),
    emit(frame(site, terminal, 18, nhandles)),
  }

  action postCrossing(site, id, kind, terminal, tag, nhandles) = {
    val latest = slot(state, site)
    all {
      not(awaitingDenial(state, id)),
      id > 0 and (id < latest.id or (id == latest.id and kind == latest.kind)),
      post({ ...frame(site, terminal, tag, nhandles), id: id, kind: kind }),
    }
  }
  action progressPosted(site, id) = all {
    progresses(slot(state, site).kind),
    postCrossing(site, id, slot(state, site).kind, false, 26, 0),
  }
  action finishHttpPosted(site, id) = postCrossing(site, id, 1, true, 21, 1)
  action deliverWorkPosted(site, id, nhandles) = postCrossing(site, id, 8, true, 10, nhandles)
  action storageAnswerPosted(site) = all {
    active(state, site) and slot(state, site).kind == 2,
    post(frame(site, true, 3, 0)),
  }

  action progress(site) = {
    val samples = keep(state.samples, f => f.site == site)
    all {
      samples.length() == 1,
      val f = samples[0]
      state' = enqueue(unsample(state, f.id), f),
    }
  }
  action finishHttp = receive(21)
  action deliverWork = receive(10)
  action progressDelivered = receive(26)
  action finishHttpDelivered = finishHttp
  action deliverWorkDelivered = deliverWork
  action storageAnswer = receive(3)
  action denialDelivered = receive(253)

  pure def deliver(s: State, f: Frame): State =
    if (current(s, f)) {
      val answered = { ...s, log: s.log.append(f) }
      if (f.terminal) close(answered, f.site) else answered
    } else s

  action turn(site, kind) = all {
    site == 0 or not(state.closed),
    val afterBatch = if (site == 0) state else start(cancel(state, site), site, kind, false)
    state' = afterBatch.queued.foldl({ ...afterBatch, queued: List(), held: 0 }, deliver),
  }

  action group(site) = all {
    not(state.closed) and state.queued.length() > 0,
    site == 0 or (active(state, site) and state.queued[0].site != site),
    val rest = { ...state, queued: List(), held: 0 }
    state' = state.queued.foldl(if (site == 0) rest else cancel(rest, site), deliver),
  }

  action step = any {
    nondet site = sites.union(Set(0)).oneOf()
    group(site),
    nondet site = sites.oneOf()
    nondet kind = kinds.oneOf()
    effect(site, kind),
    nondet site = sites.oneOf()
    deny(site, 1),
    denialDelivered,
    nondet site = sites.oneOf()
    cancelEffect(site),
    teardownEffects,
    nondet site = sites.oneOf()
    fire(site),
    nondet site = sites.oneOf()
    nondet id = Set(slot(state, site).id).oneOf()
    progressPosted(site, id),
    progressDelivered,
    nondet site = sites.oneOf()
    progress(site),
    nondet site = sites.oneOf()
    nondet id = Set(slot(state, site).id).oneOf()
    finishHttpPosted(site, id),
    finishHttpDelivered,
    nondet site = sites.oneOf()
    expireHttp(site),
    nondet site = sites.oneOf()
    nondet id = Set(slot(state, site).id).oneOf()
    nondet nhandles = Set(0, 1, 2).oneOf()
    deliverWorkPosted(site, id, nhandles),
    deliverWorkDelivered,
    nondet site = sites.oneOf()
    storageAnswerPosted(site),
    storageAnswer,
    nondet site = sites.oneOf()
    nondet terminal = Set(false, true).oneOf()
    nondet nhandles = Set(1, 2).oneOf()
    deliverHandles(site, terminal, nhandles),
    nondet site = sites.union(Set(0)).oneOf()
    nondet kind = kinds.oneOf()
    turn(site, kind),
  }

  val invNoAnswerAfterCancel = state.cancelled.indices().forall(i => {
    val c = state.cancelled[i]
    every(state.log.slice(c._2, state.log.length()), f => f.id != c._1)
  })
  val invNoAnswerAfterTeardown = state.closed implies
    state.slots.indices().forall(i => state.slots[i].phase != 1) and
    state.queued.length() == 0 and state.log.length() == state.teardownAt
  val invFinalEndsRequest = state.log.indices().forall(i =>
    state.log[i].terminal implies
      every(state.log.slice(i + 1, state.log.length()), f => f.id != state.log[i].id))
  val invUpdatesAllowed = every(state.log, f => f.terminal or updates(f.kind))
  val invNoAnswerAfterReplacement = state.log.indices().forall(i =>
    every(state.log.slice(i + 1, state.log.length()), f =>
      f.site == state.log[i].site implies f.id >= state.log[i].id))
  val invNoHandleLeak = state.held == handles(state.queued) and
    every(state.queued, f => current(state, f))
  val invOrdered = state.log.indices().forall(i =>
    every(state.log.slice(i + 1, state.log.length()), f =>
      f.id == state.log[i].id implies f.serial > state.log[i].serial))
  val invLedger = state.ledger.indices().forall(i =>
    state.ledger[i].number == i + 1 and numbered(state.ledger[i].kind) and
    (state.ledger[i].denied implies state.ledger[i].kind == 1))
  val allInvariants = and {
    invLedger,
    invNoAnswerAfterCancel, invNoAnswerAfterTeardown, invFinalEndsRequest,
    invUpdatesAllowed, invNoAnswerAfterReplacement, invNoHandleLeak, invOrdered,
    state.posted.length() <= POSTED_BOUND,
  }

  pure def bit(n: bool): int = if (n) 1 else 0
  pure def encodeFrames(fs: List[Frame]): List[int] =
    fs.foldl(List(fs.length()), (out, f) => out.concat(
      List(f.site, f.id, f.kind, f.serial, bit(f.terminal), f.tag, f.nhandles)))
  pure def decodeFrames(data: List[int], startAt: int): List[Frame] =
    0.range(data[startAt]).foldl(List(), (fs, i) => {
      val p = startAt + 1 + i * 7
      fs.append({ site: data[p], id: data[p + 1], kind: data[p + 2],
        serial: data[p + 3], terminal: data[p + 4] == 1,
        tag: data[p + 5], nhandles: data[p + 6] })
    })
  val snapshot = state.slots.foldl(
    List(SITES, POSTED_BOUND, state.lastId, state.serial, bit(state.closed)),
    (out, r) => out.concat(List(r.phase, r.id, r.kind)))
    .concat(encodeFrames(state.posted)).concat(encodeFrames(state.samples))
    .concat(encodeFrames(state.queued))
  def matches(data) = snapshot == data
  action restore(data) = {
    val p = 5 + SITES * 3
    all {
      data.length() >= p + 3 and data[0] == SITES and data[1] == POSTED_BOUND,
      {
        val posted = decodeFrames(data, p)
        val samples = decodeFrames(data, p + 1 + posted.length() * 7)
        val queued = decodeFrames(data, p + 2 + (posted.length() + samples.length()) * 7)
        all {
          data.length() == p + 3 + (posted.length() + samples.length() + queued.length()) * 7,
          state' = {
            slots: 0.range(SITES).foldl(List(), (slots, i) => {
              val j = 5 + i * 3
              slots.append({ phase: data[j], id: data[j + 1], kind: data[j + 2] })
            }),
            lastId: data[2], serial: data[3], closed: data[4] == 1,
            posted: posted, samples: samples, queued: queued, held: handles(queued),
            ledger: List(), log: List(), cancelled: List(), teardownAt: if (data[4] == 1) 0 else -1
          },
        }
      },
    }
  }
}

// Supports both macOS specialized service actions and Windows M1 unified
// `answer [id, tag, ends, handles, id]` across all service kinds.
module service_requests_rules {
  const SITES: int
  const POSTED_BOUND: int
  import service_requests_machine(SITES = SITES, POSTED_BOUND = POSTED_BOUND) as requests
  var origin: List[int]
  var nativeState: List[int]
  pure val phases = 0.to(5)
  pure val bits = Set(0, 1)
  pure def denial(data) = data.length() == 4
  pure def validNative(data) = all {
    data.length() == 8,
    data[3] >= 0 and data[3] <= 65535,
    bits.contains(data[4]),
    phases.contains(data[5]),
    bits.contains(data[6]) and bits.contains(data[7]),
    data[5] != 0 or (data[6] == 0 and data[7] == 0),
  }

  action restore(data) = all {
    data[0] == SITES and SITES == 1 and data[1] == POSTED_BOUND and POSTED_BOUND == 1,
    data[2] > 0 and data[2] <= 9007199254740991,
    if (denial(data)) data[3] >= -1 else validNative(data),
    origin' = data.slice(0, if (denial(data)) 4 else 5),
    nativeState' = if (denial(data)) List() else data.slice(5, 8),
    requests::init,
  }
  def isDenial = denial(origin)
  def matches(data) =
    if (isDenial) origin == data and requests::allInvariants
    else origin.concat(nativeState) == data
  action sameDenial = all { origin' = origin, nativeState' = nativeState }
  action sameNative = all { origin' = origin, requests::state' = requests::state }
  def identity = origin.slice(2, 3)

  action capture_deny(args) = all {
    isDenial,
    args == List(origin[2], 1, origin[3] + 1),
    requests::state.lastId == 0,
    requests::deny(1, 1), sameDenial,
  }
  action capture_denialDelivered(args) = all {
    isDenial,
    args == List(origin[2], 253),
    requests::active(requests::state, 1),
    requests::denialDelivered, sameDenial,
  }
  action capture_turn(args) = all {
    isDenial, args == identity,
    requests::state.queued.length() == 1,
    requests::turn(0, 1), sameDenial,
  }

  action capture_effect(args) = all {
    not(isDenial), args == identity, nativeState[0] == 0,
    nativeState' = List(1, 0, 0), sameNative,
  }
  action closeNative(args, phase) = all {
    not(isDenial), args == identity, nativeState[0] == 1,
    nativeState' = nativeState.replaceAt(0, phase), sameNative,
  }
  action capture_cancelEffect(args) =
    if (isDenial) all {
      args == identity,
      requests::active(requests::state, 1),
      requests::cancelEffect(1), sameDenial,
    } else closeNative(args, 3)
  action capture_teardownEffects(args) = closeNative(args, 4)

  action posted(args, kinds, progress) = all {
    not(isDenial), args == identity, kinds.contains(origin[3]),
    Set(1, 3, 4, 5).contains(nativeState[0]),
    progress implies origin[4] == 1,
    progress or nativeState[1] == 0,
    nativeState' = nativeState.replaceAt(if (progress) 2 else 1, 1),
    sameNative,
  }
  action capture_progressPosted(args) = posted(args, Set(1, 8), true)
  action capture_finishHttpPosted(args) = posted(args, Set(1), false)
  action capture_deliverWorkPosted(args) = posted(args, Set(8), false)
  action capture_fileAnswerPosted(args) = posted(args, Set(13), false)
  action capture_storageAnswerPosted(args) = posted(args, Set(2, 17), false)

  action delivered(args, needsPost, allowNonFinal) = all {
    not(isDenial), nativeState[0] == 1,
    args.length() == 5 and args.slice(0, 1) == identity and args.slice(4, 5) == identity,
    args[1] >= 0 and args[1] <= 65535 and bits.contains(args[2]) and args[3] >= 0,
    allowNonFinal or args[2] == 1 or origin[4] == 1,
    needsPost implies nativeState[1] == 1,
    nativeState' = if (args[2] == 0) nativeState
      else nativeState.replaceAt(0, if (args[1] == 7) 5 else 2),
    sameNative,
  }
  action capture_progress(args) = all {
    Set(1, 8).contains(origin[3]) and args[1] == 26 and args[2] == 0,
    delivered(args, false, false),
  }
  action capture_finishHttp(args) = all {
    origin[3] == 1 and Set(2, 21, 253).contains(args[1]) and args[2] == 1,
    delivered(args, false, false),
  }
  action capture_expireHttp(args) = all {
    origin[3] == 1 and args[1] == 7 and args[2] == 1,
    delivered(args, false, false),
  }
  def neverStarted(args) = Set(11, 195).contains(args[1]) and
    nativeState.slice(1, 3) == List(0, 0) and args[3] == 0
  action capture_deliverWork(args) = all {
    origin[3] == 8 and Set(7, 10, 11, 195).contains(args[1]) and args[2] == 1,
    args[1] == 195 implies neverStarted(args),
    delivered(args, args[1] != 7 and not(neverStarted(args)), false),
  }
  action capture_fileAnswer(args) = all {
    Set(13, 14).contains(origin[3]) and Set(13, 18, 19).contains(args[1]),
    args[2] == 1 or (origin[3] == 13 and args[1] == 18),
    delivered(args, args[2] == 1 and args[1] == 18, false),
  }
  action capture_storageAnswer(args) = all {
    Set(2, 17).contains(origin[3]) and Set(3, 4).contains(args[1]) and args[2] == 1,
    delivered(args, true, false),
  }
  action capture_fire(args) = all {
    Set(3, 4).contains(origin[3]) and args[1] == 5 and args[2] == (if (origin[3] == 3) 1 else 0),
    delivered(args, false, false),
  }
  // Windows `effects.rs` emits `answer` for all service kinds, with `ends` 0 or 1.
  action capture_answer(args) = delivered(args, false, true)

  action checkpoint =
    if (isDenial) all {
      requests::allInvariants,
      requests::state.lastId == 1,
      not(requests::active(requests::state, 1)),
      requests::state.log.length() + requests::state.cancelled.length() == 1,
      requests::state' = requests::state,
      sameDenial,
    } else all {
      nativeState[0] > 0,
      nativeState' = nativeState,
      sameNative,
    }
}

module service_requests {
  import service_requests_machine(SITES = 3, POSTED_BOUND = 4).*

  import service_requests_rules(SITES = 1, POSTED_BOUND = 1) as nativeTrace

  run nativeWorkerCaptureTest = nativeTrace::restore(List(1, 1, 7, 8, 0, 0, 0, 0))
    .then(nativeTrace::capture_effect(List(7)))
    .then(nativeTrace::capture_deliverWorkPosted(List(7)))
    .expect(nativeTrace::matches(List(1, 1, 7, 8, 0, 1, 1, 0)))
    .then(nativeTrace::capture_deliverWork(List(7, 10, 1, 2, 7)))
    .then(nativeTrace::checkpoint)
    .expect(nativeTrace::matches(List(1, 1, 7, 8, 0, 2, 1, 0)))

  run refusedWorkCaptureTest = nativeTrace::restore(List(1, 1, 7, 8, 0, 0, 0, 0))
    .then(nativeTrace::capture_effect(List(7)))
    .then(nativeTrace::capture_deliverWork(List(7, 11, 1, 0, 7)))
    .then(nativeTrace::checkpoint)
    .expect(nativeTrace::matches(List(1, 1, 7, 8, 0, 2, 0, 0)))

  run unsentWorkCaptureTest = nativeTrace::restore(List(1, 1, 7, 8, 0, 0, 0, 0))
    .then(nativeTrace::capture_effect(List(7)))
    .then(nativeTrace::capture_deliverWork(List(7, 195, 1, 0, 7)))
    .then(nativeTrace::checkpoint)
    .expect(nativeTrace::matches(List(1, 1, 7, 8, 0, 2, 0, 0)))

  run unsentWorkHasNoPostCaptureTest = nativeTrace::restore(List(1, 1, 7, 8, 0, 0, 0, 0))
    .then(nativeTrace::capture_effect(List(7)))
    .then(nativeTrace::capture_deliverWorkPosted(List(7)))
    .then(nativeTrace::capture_deliverWork(List(7, 195, 1, 0, 7)))
    .fail()

  run outputNeedsAPostCaptureTest = nativeTrace::restore(List(1, 1, 7, 8, 0, 0, 0, 0))
    .then(nativeTrace::capture_effect(List(7)))
    .then(nativeTrace::capture_deliverWork(List(7, 10, 1, 0, 7)))
    .fail()

  run refusalHasNoHandlesCaptureTest = nativeTrace::restore(List(1, 1, 7, 8, 0, 0, 0, 0))
    .then(nativeTrace::capture_effect(List(7)))
    .then(nativeTrace::capture_deliverWork(List(7, 11, 1, 1, 7)))
    .fail()

  run nativeProgressCaptureTest = nativeTrace::restore(List(1, 1, 7, 8, 1, 0, 0, 0))
    .then(nativeTrace::capture_effect(List(7)))
    .then(nativeTrace::capture_progressPosted(List(7)))
    .then(nativeTrace::capture_deliverWorkPosted(List(7)))
    .then(nativeTrace::capture_progress(List(7, 26, 0, 0, 7)))
    .then(nativeTrace::capture_deliverWork(List(7, 10, 1, 0, 7)))
    .then(nativeTrace::checkpoint)
    .expect(nativeTrace::matches(List(1, 1, 7, 8, 1, 2, 1, 1)))

  run lateFileProducerCaptureTest = nativeTrace::restore(List(1, 1, 7, 13, 0, 1, 0, 0))
    .then(nativeTrace::capture_cancelEffect(List(7)))
    .then(nativeTrace::capture_fileAnswerPosted(List(7)))
    .then(nativeTrace::checkpoint)
    .expect(nativeTrace::matches(List(1, 1, 7, 13, 0, 3, 1, 0)))

  run cancelBeforeDenialDeliveredTest = init
    .then(deny(1, 1)).then(cancelEffect(1)).then(effect(1, 1))
    .then(denialDelivered).then(turn(0, 1))
    .expect(state.log == List() and active(state, 1) and
      state.ledger[0].denied and state.ledger[1].number == 2 and
      not(state.ledger[1].denied) and allInvariants)

  run denialDeliveredTest = init
    .then(deny(2, 1)).then(denialDelivered).then(turn(0, 1))
    .expect(state.log.length() == 1 and state.log[0].tag == 253 and
      not(active(state, 2)) and allInvariants)

  run progressCancelDropTest = init
    .then(effect(1, 1)).then(progressPosted(1, 1)).then(progressDelivered)
    .then(progressPosted(1, 1)).then(progressDelivered).then(progress(1))
    .then(turn(0, 1)).then(cancelEffect(1)).then(effect(1, 1)).then(finishHttpPosted(1, 1))
    .then(finishHttpDelivered).then(turn(0, 1))
    .expect(state.log.foldl(List(), (out, f) => out.append(f.tag)) == List(26) and state.log[0].serial == 2 and allInvariants)

  run lastReportBeforeTheAnswerTest = init
    .then(effect(1, 8)).then(progressPosted(1, 1)).then(progressDelivered)
    .then(progressPosted(1, 1)).then(deliverWorkPosted(1, 1, 0)).then(progressDelivered)
    .then(deliverWork).then(group(0))
    .expect(state.log.foldl(List(), (out, f) => out.append((f.serial, f.tag))) == List((2, 26), (3, 10)) and allInvariants)

  run cancelledInItsGroupTest = init
    .then(effect(1, 3)).then(effect(2, 8)).then(effect(3, 3))
    .then(fire(1)).then(deliverWorkPosted(2, 2, 2)).then(deliverWork).then(fire(3))
    .then(group(2))
    .expect(state.log.foldl(List(), (out, f) => out.append(f.site)) == List(1, 3) and
      sites.forall(site => not(active(state, site))) and state.held == 0 and allInvariants)

  run intervalTickCancelTest = init
    .then(effect(1, 4)).then(fire(1)).then(fire(1)).then(turn(0, 1))
    .then(fire(1)).then(turn(1, 3))
    .expect(state.log.foldl(List(), (out, f) => out.append(f.serial)) == List(1, 2)
      and slot(state, 1) == { phase: 1, id: 2, kind: 3 } and allInvariants)

  run storageCancelReplaceTest = init
    .then(effect(1, 2)).then(storageAnswerPosted(1)).then(cancelEffect(1))
    .then(effect(1, 2)).then(storageAnswerPosted(1)).then(storageAnswer)
    .then(storageAnswer).then(turn(0, 1))
    .expect(state.log.length() == 1 and state.log[0].id == 2 and allInvariants)

  run jobFilesRaceCancelTest = init
    .then(effect(1, 8)).then(deliverWorkPosted(1, 1, 2)).then(deliverWorkDelivered)
    .expect(state.held == 2)
    .then(cancelEffect(1)).expect(state.held == 0)
    .then(deliverWorkPosted(1, 1, 2)).then(deliverWorkDelivered)
    .then(turn(0, 1)).expect(state.log == List() and state.held == 0 and allInvariants)

  run teardownMixedInFlightTest = init
    .then(effect(1, 3)).then(effect(2, 4)).then(effect(3, 1))
    .then(fire(1)).then(deliverHandles(2, false, 2)).then(progressPosted(3, 3))
    .then(teardownEffects).then(progressDelivered).then(turn(0, 1))
    .expect(state.closed and state.log == List() and state.held == 0 and allInvariants)

  run snapshotRoundTripTest = {
    val data = List(3, 4, 2, 3, 0, 1, 1, 1, 1, 2, 4, 0, 0, 0,
      1, 1, 1, 1, 2, 1, 21, 1,
      1, 1, 1, 1, 1, 0, 26, 0,
      1, 2, 2, 4, 3, 0, 18, 2)
    restore(data).expect(matches(data) and allInvariants)
      .then(finishHttpDelivered).then(turn(0, 1))
      .expect(state.samples == List() and state.log.length() == 3 and allInvariants)
  }
}
