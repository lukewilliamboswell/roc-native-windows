// Each slot is one request. Producer actions describe a crossing
// without moving the main actor's lifecycle or adding an author-facing row.
// The one exception is `post`: the producer itself says that its work starts,
// once it has its place. The main actor may have cancelled the request first.
module effect_records_machine {
  const IDS: int
  type Flight = {
    kind: int, command: bool, phase: str, started: bool,
    posted: int, crossed: bool, rows: List[str],
  }
  var state: List[Flight]

  pure val fresh = {
    kind: 0, command: false, phase: "fresh", started: false,
    posted: -1, crossed: false, rows: List(),
  }
  val ids = 1.to(IDS)
  action init = state' = 0.range(IDS).foldl(List(), (slots, _) => slots.append(fresh))

  def flight(id: int): Flight = state[id - 1]
  pure def live(f: Flight): bool =
    Set("asked", "queued", "running").contains(f.phase)
  // Kind 8 is a job with one answer, and kind 184 is a job with a stream.
  pure def worker(f: Flight): bool = Set(8, 184).contains(f.kind)
  // Whether a request queues work is for its handler, so no list of kinds is here.
  // Kind 1, HTTP, has its own transfer.
  pure def queuesWork(f: Flight): bool = not(f.command) and f.kind != 1
  pure def reply(outcome: int): bool = Set(0, 3, 4, 5).contains(outcome)

  action update(id, f) = state' = state.replaceAt(id - 1, f)
  pure def row(f: Flight, phase: str, event: str): Flight =
    { ...f, phase: phase, rows: f.rows.append(event) }

  // A posted request waits until the engine has a slot for it. It is sent
  // later as any other, or dropped before that.
  action wait(id, kind) = all {
    flight(id).phase == "fresh",
    kind >= 0 and kind <= 65535 and kind != 102,
    update(id, row({ ...fresh, kind: kind }, "waiting", "waiting")),
  }
  action begin(id, kind, command) = all {
    val f = flight(id)
    f.phase == "fresh" or (f.phase == "waiting" and f.kind == kind and not(command)),
    kind >= 0 and kind <= 65535,
    update(id, row({ ...flight(id), kind: kind, command: command }, "asked", "requested")),
  }
  action effect(id, kind) = begin(id, kind, kind == 102)
  action startWork(id) = {
    val f = flight(id)
    all {
      f.phase == "asked" and queuesWork(f),
      update(id, row(f, "queued", "queued")),
    }
  }
  action post(id) = {
    val f = flight(id)
    all {
      f.phase == "queued",
      update(id, row({ ...f, started: true }, "running", "started")),
    }
  }
  action progress(id) = {
    val f = flight(id)
    all {
      f.kind == 1 or (f.kind == 8 and f.phase == "running"),
      not(f.command) and live(f) and not(f.crossed),
      update(id, row(f, f.phase, "progress")),
    }
  }

  action resultPosted(id, outcome) = {
    val f = flight(id)
    all {
      live(f) or count(f.rows, Set("cancelled", "timed-out")) == 1,
      (not(f.command) and f.kind == 1) or (queuesWork(f) and f.started),
      f.posted == -1 and outcome >= 0 and outcome <= 5,
      update(id, { ...f, posted: outcome }),
    }
  }
  action resultDelivered(id, outcome) = {
    val f = flight(id)
    all {
      live(f) and not(f.crossed),
      outcome >= 0 and outcome <= 5 and outcome == f.posted and outcome != 1,
      update(id, { ...f, crossed: true }),
    }
  }
  // Work that succeeded can still fail on the main thread: the page has no room for
  // the file's handle, or the clipboard has something newer. Failed work stays failed.
  pure def matchingReply(f: Flight, outcome: int): bool =
    if (f.crossed)
      outcome == f.posted or (queuesWork(f) and f.posted == 0 and outcome == 3)
    else f.posted == -1

  action finishHttp(id, outcome) = {
    val f = flight(id)
    all {
      f.kind == 1 and not(f.command) and live(f),
      Set(0, 3).contains(outcome) and matchingReply(f, outcome),
      update(id, row(f, "answered", "completed")),
    }
  }
  action complete(id, outcome) = {
    val f = flight(id)
    all {
      live(f) and (
        if (f.command) outcome == 0
        else f.kind != 1 and not(worker(f) and f.started) and
          reply(outcome) and (matchingReply(f, outcome) and (not(f.started) or f.crossed))
      ),
      update(id, row(f, "answered", "completed")),
    }
  }
  action workerReplied(id, outcome) = {
    val f = flight(id)
    all {
      worker(f) and f.phase == "running" and f.crossed,
      reply(outcome) and matchingReply(f, outcome),
      update(id, row(f, "answered", "completed")),
    }
  }
  action timedOut(id) = {
    val f = flight(id)
    all {
      not(f.command) and live(f) and (f.kind == 1 or worker(f)),
      not(f.crossed) or f.posted == 2,
      update(id, row(f, "timedOut", "timed-out")),
    }
  }
  pure def cancel(f: Flight): Flight =
    if (live(f) or f.phase == "waiting") row(f, "cancelled", "cancelled") else { ...f, phase: "cancelled" }
  pure def cancellable(f: Flight): bool =
    not(f.command) and not(f.crossed and live(f)) and
      (live(f) or Set("waiting", "answered", "timedOut").contains(f.phase))
  action cancelEffect(id) = all {
    cancellable(flight(id)),
    update(id, cancel(flight(id))),
  }
  action teardownEffects(id) = all {
    cancellable(flight(id)),
    update(id, cancel(flight(id))),
  }
  action send(id) = {
    val f = flight(id)
    all {
      not(f.command) and Set("answered", "timedOut").contains(f.phase),
      update(id, row(f, "delivered", "delivered")),
    }
  }

  action step = any {
    nondet id = ids.oneOf()
    nondet kind = Set(1, 3, 8, 13, 65).oneOf()
    wait(id, kind),
    nondet id = ids.oneOf()
    nondet kind = Set(1, 3, 8, 13, 65, 102, 184).oneOf()
    effect(id, kind),
    nondet id = ids.oneOf()
    startWork(id),
    nondet id = ids.oneOf()
    post(id),
    nondet id = ids.oneOf()
    progress(id),
    nondet id = ids.oneOf()
    nondet outcome = Set(0, 1, 2, 3, 4, 5).oneOf()
    resultPosted(id, outcome),
    nondet id = ids.oneOf()
    nondet outcome = Set(flight(id).posted).oneOf()
    resultDelivered(id, outcome),
    nondet id = ids.oneOf()
    nondet outcome = Set(0, 3).oneOf()
    finishHttp(id, outcome),
    nondet id = ids.oneOf()
    nondet outcome = Set(0, 3, 4, 5).oneOf()
    complete(id, outcome),
    nondet id = ids.oneOf()
    nondet outcome = Set(0, 3, 4, 5).oneOf()
    workerReplied(id, outcome),
    nondet id = ids.oneOf()
    timedOut(id),
    nondet id = ids.oneOf()
    cancelEffect(id),
    nondet id = ids.oneOf()
    teardownEffects(id),
    nondet id = ids.oneOf()
    send(id),
  }

  pure val terminal = Set("completed", "timed-out", "cancelled")
  pure def count(rows: List[str], events: Set[str]): int =
    rows.foldl(0, (n, event) => if (events.contains(event)) n + 1 else n)
  pure def ordered(rows: List[str]): bool = rows.indices().forall(i => {
    val before = rows.slice(0, i)
    val event = rows[i]
    if (i == 0) event == "requested" or event == "waiting"
    else if (event == "requested") before == List("waiting")
    else if (event == "queued") before[i - 1] == "requested"
    else if (event == "started") before[i - 1] == "queued"
    else if (event == "progress" or terminal.contains(event)) count(before, terminal) == 0
    else if (event == "delivered")
      Set("completed", "timed-out").contains(before[i - 1]) and i == rows.length() - 1
    else false
  })
  val allInvariants = ids.forall(id => {
    val f = flight(id)
    val rows = f.rows
    and {
      ordered(rows),
      count(rows, terminal) <= 1,
      (f.phase == "fresh") == (rows.length() == 0),
      f.crossed implies f.posted >= 0,
      f.command implies
        (rows == List("requested") or rows == List("requested", "completed")),
      f.phase == "cancelled" implies count(rows, Set("delivered")) == 0,
      f.started == (count(rows, Set("started")) == 1),
    }
  })
}

// An initial snapshot binds the capture's immutable identity to slot 1.
// The capture validator checks author-facing rows and thread/turn links.
// Supports both the macOS effect lifecycle and Windows `host/src/effects.rs`
// + `host/src/window/recording.rs` transitions.
module effect_records_rules {
  const IDS: int
  import effect_records_machine(IDS = IDS) as records
  var origin: List[int]

  action restore(data) = all {
    IDS == 1 and data.length() == 3 and data[0] == IDS,
    data[1] <= 9007199254740991 and data[2] >= 0 and data[2] <= 65535,
    origin' = data,
    records::init,
  }
  def matches(data) = origin == data and records::allInvariants
  def argsMatch(args) =
    args.length() == 3 and args[0] == origin[1] and args[1] == origin[2] and
      args[2] >= 0 and args[2] <= 5
  action same = origin' = origin
  action keepState = records::state' = records::state
  action capture_effect(args) = all {
    val waited = records::flight(1).phase == "waiting"
    if (waited) args.length() == 3 and args[0] > 0 and args[0] < origin[1] and args[1] == origin[2]
    else argsMatch(args),
    args[2] == 0,
    records::begin(1, args[1], args[0] < 0),
    origin' = origin.replaceAt(1, args[0]),
  }
  // Windows `Effects` emits `wait` (`Queued`) after `effect`, while macOS emits
  // `wait` before `effect`. Both transition into a queued/waiting state.
  action capture_wait(args) = {
    val f = records::flight(1)
    all {
      argsMatch(args) and args[2] == 0,
      if (f.phase == "fresh") records::wait(1, args[1])
      else all {
        f.phase == "asked" and not(f.command),
        records::update(1, records::row(f, "queued", "queued")),
      },
      same,
    }
  }
  // Windows emits `startWork` for `EffectEvent::Started` (directly from `asked`
  // or from `queued`).
  action capture_startWork(args) = {
    val f = records::flight(1)
    all {
      argsMatch(args) and args[2] == 0,
      Set("asked", "queued").contains(f.phase) and not(f.command),
      val queued = if (f.phase == "asked") records::row(f, "queued", "queued") else f
      records::update(1, records::row({ ...queued, started: true }, "running", "started")),
      same,
    }
  }
  action capture_post(args) = all { argsMatch(args) and args[2] == 0, records::post(1), same }
  action capture_progress(args) = {
    val f = records::flight(1)
    all {
      argsMatch(args) and args[2] == 0,
      not(f.command) and records::live(f) and not(f.crossed),
      records::update(1, records::row(f, f.phase, "progress")),
      same,
    }
  }
  action capture_resultPosted(args) = all { argsMatch(args), records::resultPosted(1, args[2]), same }
  // On macOS, `resultDelivered` crosses from producer (`posted >= 0`) to main.
  // On Windows, `TurnScope` emits `resultDelivered` when delivering `Event::Answer`
  // after `complete` / `timedOut` (or during `progress` for non-final frames).
  action capture_resultDelivered(args) = {
    val f = records::flight(1)
    all {
      argsMatch(args),
      if (f.posted >= 0) records::resultDelivered(1, args[2])
      else all {
        args[2] == 0,
        Set("asked", "queued", "running", "answered", "timedOut", "delivered").contains(f.phase),
        if (Set("answered", "timedOut").contains(f.phase))
          records::update(1, records::row(f, "delivered", "delivered"))
        else keepState,
      },
      same,
    }
  }
  action capture_finishHttp(args) = all { argsMatch(args), records::finishHttp(1, args[2]), same }
  action capture_complete(args) = {
    val f = records::flight(1)
    all {
      argsMatch(args),
      if (f.posted >= 0) records::complete(1, args[2])
      else if (f.phase == "cancelled" and args[2] == 3) keepState
      else all {
        records::live(f),
        records::update(1, records::row(f, "answered", "completed")),
      },
      same,
    }
  }
  action capture_workerReplied(args) = all { argsMatch(args), records::workerReplied(1, args[2]), same }
  action capture_timedOut(args) = {
    val f = records::flight(1)
    all {
      argsMatch(args) and Set(0, 2, 4).contains(args[2]),
      not(f.command) and records::live(f),
      not(f.crossed) or f.posted == 2,
      records::update(1, records::row(f, "timedOut", "timed-out")),
      same,
    }
  }
  action capture_cancelEffect(args) = {
    val f = records::flight(1)
    all {
      argsMatch(args) and Set(0, 1, 3).contains(args[2]),
      records::cancellable(f),
      records::update(1, records::cancel(f)),
      same,
    }
  }
  action capture_teardownEffects(args) = all { argsMatch(args) and args[2] == 1, records::teardownEffects(1), same }
  action capture_send(args) = all { argsMatch(args) and args[2] == 0, records::send(1), same }
  action checkpoint = all {
    records::allInvariants,
    val f = records::flight(1)
    f.phase != "fresh" and not(f.crossed and records::live(f)) and
      (f.command implies f.phase == "answered"),
    keepState,
    same,
  }
}

module effect_records {
  import effect_records_machine(IDS = 3).*

  run waitedForASlotTest = init
    .then(wait(1, 8)).then(wait(2, 65)).then(wait(3, 1))
    .then(effect(1, 8)).then(startWork(1)).then(post(1))
    .then(cancelEffect(2)).then(teardownEffects(3))
    .expect(flight(1).rows == List("waiting", "requested", "queued", "started") and
      flight(2).rows == List("waiting", "cancelled") and
      flight(3).rows == List("waiting", "cancelled") and allInvariants)

  // A kind that the model knows nothing of queues as any other.
  run otherKindQueuesTest = init
    .then(effect(1, 206)).then(startWork(1)).then(post(1))
    .then(resultPosted(1, 0)).then(resultDelivered(1, 0)).then(complete(1, 0)).then(send(1))
    .expect(flight(1).rows == List("requested", "queued", "started", "completed", "delivered") and allInvariants)

  run httpQueuesNothingTest = init.then(effect(1, 1)).then(startWork(1)).fail()

  run httpResultIsFinalTest = init
    .then(effect(1, 1)).then(resultPosted(1, 0)).then(resultDelivered(1, 0)).then(finishHttp(1, 3)).fail()

  run answerBeforeItsResultTest = init
    .then(effect(1, 228)).then(startWork(1)).then(post(1)).then(resultPosted(1, 0)).then(complete(1, 0)).fail()

  run mainThreadRefusesTheResultTest = init
    .then(effect(1, 64)).then(startWork(1)).then(post(1))
    .then(resultPosted(1, 0)).then(resultDelivered(1, 0)).then(complete(1, 3)).then(send(1))
    .expect(flight(1).rows == List("requested", "queued", "started", "completed", "delivered") and allInvariants)

  run failedWorkDoesNotCompleteTest = init
    .then(effect(1, 64)).then(startWork(1)).then(post(1))
    .then(resultPosted(1, 3)).then(resultDelivered(1, 3)).then(complete(1, 0)).fail()

  run waitsOnceTest = init.then(effect(1, 8)).then(wait(1, 8)).fail()

  run cancelRacesCompletionTest = init
    .then(effect(1, 13)).then(startWork(1)).then(post(1))
    .then(resultPosted(1, 0)).then(cancelEffect(1))
    .expect(flight(1).rows == List("requested", "queued", "started", "cancelled") and allInvariants)

  // A request cancelled while it waits for a place never starts.
  run cancelledWhileWaitingTest = init
    .then(effect(1, 13)).then(startWork(1))
    .then(effect(2, 14)).then(startWork(2)).then(post(2))
    .then(cancelEffect(1))
    .then(resultPosted(2, 0)).then(resultDelivered(2, 0)).then(complete(2, 0)).then(send(2))
    .expect(flight(1).rows == List("requested", "queued", "cancelled") and
      flight(2).rows == List("requested", "queued", "started", "completed", "delivered") and allInvariants)

  run cancelledWhileWaitingCannotStartTest = init
    .then(effect(1, 13)).then(startWork(1)).then(cancelEffect(1)).then(post(1)).fail()

  run timeoutThenLateReplyTest = init
    .then(effect(1, 1)).then(timedOut(1)).then(send(1)).then(resultPosted(1, 3))
    .expect(flight(1).rows == List("requested", "timed-out", "delivered") and allInvariants)

  // The user gives the second save no place, and the third is written after
  // its page has gone.
  run saveTest = init
    .then(effect(1, 102)).then(complete(1, 0))
    .then(effect(2, 65)).then(complete(2, 0)).then(send(2))
    .then(effect(3, 65)).then(startWork(3)).then(post(3))
    .then(teardownEffects(3)).then(resultPosted(3, 0))
    .expect(flight(1).rows == List("requested", "completed") and
      flight(2).rows == List("requested", "completed", "delivered") and
      flight(3).rows == List("requested", "queued", "started", "cancelled") and allInvariants)

  run streamEndsAsAWorkerTest = init
    .then(effect(1, 184)).then(startWork(1)).then(post(1))
    .then(resultPosted(1, 0)).then(resultDelivered(1, 0)).then(workerReplied(1, 0)).then(send(1))
    .expect(flight(1).rows == List("requested", "queued", "started", "completed", "delivered") and allInvariants)

  // The job's last report reaches the page after its result was posted.
  run lastReportBeforeTheAnswerTest = init
    .then(effect(1, 8)).then(startWork(1)).then(post(1)).then(progress(1))
    .then(resultPosted(1, 0)).then(progress(1))
    .then(resultDelivered(1, 0)).then(workerReplied(1, 0)).then(send(1))
    .expect(flight(1).rows == List("requested", "queued", "started", "progress", "progress", "completed", "delivered") and allInvariants)

  run streamHasNoProgressTest = init
    .then(effect(1, 184)).then(startWork(1)).then(post(1)).then(progress(1)).fail()

  run startedStreamCannotCompleteTest = init
    .then(effect(1, 184)).then(startWork(1)).then(post(1))
    .then(resultPosted(1, 0)).then(resultDelivered(1, 0)).then(complete(1, 0)).fail()

  run reloadWithFlightsTest = init
    .then(effect(1, 1)).then(effect(2, 8)).then(startWork(2)).then(post(2))
    .then(resultPosted(2, 0)).then(resultDelivered(2, 0)).then(workerReplied(2, 0))
    .then(teardownEffects(1)).then(teardownEffects(2)).then(resultPosted(1, 1))
    .then(effect(3, 1)).then(finishHttp(3, 3)).then(send(3))
    .expect(flight(1).rows == List("requested", "cancelled") and
      flight(2).rows == List("requested", "queued", "started", "completed") and
      flight(3).rows == List("requested", "completed", "delivered") and allInvariants)
}
