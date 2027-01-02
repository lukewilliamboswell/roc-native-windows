// -*- mode: Bluespec; -*-

/**
 * Formal model of a streaming task's delivery queue: the module `stream` of
 * the crate `host-scheduler` (`host/crates/host-scheduler/src/stream.rs`),
 * whose actions here are its methods (`emit`, `arm`, `take`, `close`).
 * Its shell is `host/src/effects/streams.rs`: the hosted call
 * `roc_stream_emit` on the job's fiber, and the page's pump in
 * `Effects::poll`.
 *
 * One stream. The job emits numbered updates and may finish; the queue
 * buffers what the job emitted and the page has not read (queued, then
 * unread); when it is full the update is held and the job waits on its
 * latch (`host_reactor::wait`), armed with nothing held on its frame. The
 * pump takes only once it has run every turn it was handed, so what it took
 * last time is read; each update is its own turn, and the job's end is one
 * more turn after the updates. Disposing the site closes the queue and
 * stops the job.
 *
 * The latch itself (one fire per registration) is `models/host_reactor.qnt`;
 * here a fire is one flag.
 */
module stream_delivery {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// `Limits::updates`.
  pure val K: int = 2

  /// Updates one run emits at most.
  pure val MAX: int = 4

  /// A turn that carries the job's end, after its updates.
  pure val END: int = -1

  /// `stream::Keep`.
  type Keep =
    | All
    | Latest

  /// `stream::Producer`, the queue's view of the job.
  type Producer =
    | PRunning
    | PBlocked
    | PParked

  /// The job's own phase.
  type Job =
    | Running
    | Holding    // its update is held; it has not armed its latch
    | Sleeping   // armed and parked (or about to park) on its latch
    | Finished   // returned; its end is on the way to the page
    | Stopped    // stopped by the page's close

  // =========================================================================
  // 2. State Variables
  // =========================================================================

  var keep: Keep
  /// `Delivery.queued`, by update number.
  var queued: List[int]
  /// `Delivery.unread`: taken by the pump, its turns not yet all run.
  var unread: int
  /// `Delivery.held`, -1 for none.
  var held: int
  var producer: Producer
  var closed: bool

  var job: Job
  /// Updates the job has emitted: the next one's number.
  var emitted: int
  /// The job's latch has fired (or is owed a fire) for its current wait.
  var fired: bool
  /// The job finished and its end has not been handed to the page yet.
  var endPending: bool

  /// Turns handed to the page and not yet run, in order.
  var turns: List[int]
  /// Updates the page's site saw, in order.
  var page: List[int]
  var pageEnded: bool

  /// Ghosts.
  var deliveredAfterEnd: bool
  var deliveredAfterClose: bool
  var wakesThisWait: int
  var lastAction: str

  // =========================================================================
  // 3. Pure Helpers
  // =========================================================================

  def inFlight: int = queued.length() + unread

  def hasRoom: bool = inFlight < K

  pure def increasing(l: List[int]): bool =
    l.indices().forall(i => i == 0 or l[i - 1] < l[i])

  // =========================================================================
  // 4. Actions
  // =========================================================================

  /// A fresh stream that keeps `k`.
  action initKeeping(k: Keep): bool = all {
      keep' = k,
      queued' = List(),
      unread' = 0,
      held' = -1,
      producer' = PRunning,
      closed' = false,
      job' = Running,
      emitted' = 0,
      fired' = false,
      endPending' = false,
      turns' = List(),
      page' = List(),
      pageEnded' = false,
      deliveredAfterEnd' = false,
      deliveredAfterClose' = false,
      wakesThisWait' = 0,
      lastAction' = "init",
  }

  action init: bool = {
    nondet k = Set(All, Latest).oneOf()
    initKeeping(k)
  }

  action unchangedPage: bool = all {
    turns' = turns,
    page' = page,
    pageEnded' = pageEnded,
    deliveredAfterEnd' = deliveredAfterEnd,
    deliveredAfterClose' = deliveredAfterClose,
  }

  /// `Delivery::emit`, from `roc_stream_emit` on the job's fiber.
  action emit: bool = all {
    job == Running,
    emitted < MAX,
    emitted' = emitted + 1,
    if (closed) all {
      // `Emit::Closed`: dropped; the stop is on its way.
      queued' = queued, held' = held, producer' = producer, job' = job,
    } else if (keep == Latest) all {
      // Queued, or `Emit::Replaced`: one queued update at most.
      queued' = List(emitted),
      held' = held, producer' = producer, job' = job,
    } else if (hasRoom) all {
      queued' = queued.append(emitted),
      held' = held, producer' = producer, job' = job,
    } else all {
      // `Emit::Held`: the update stays with the queue, not on the frame.
      queued' = queued, held' = emitted, producer' = PBlocked, job' = Holding,
    },
    keep' = keep, unread' = unread, closed' = closed,
    fired' = fired, endPending' = endPending,
    wakesThisWait' = 0,
    unchangedPage,
    lastAction' = "emit",
  }

  /// The job armed its latch, then `Delivery::arm` under the queue's lock.
  action arm: bool = all {
    job == Holding,
    job' = Sleeping,
    if (producer == PBlocked) all {
      producer' = PParked, fired' = fired, wakesThisWait' = wakesThisWait,
    } else all {
      // A take let the update in before the latch was armed: the job
      // fires its own latch.
      producer' = producer, fired' = true, wakesThisWait' = wakesThisWait + 1,
    },
    keep' = keep, queued' = queued, unread' = unread, held' = held, closed' = closed,
    emitted' = emitted, endPending' = endPending,
    unchangedPage,
    lastAction' = "arm",
  }

  /// The fired latch resumes the job (`wait_park` returns).
  action resume: bool = all {
    job == Sleeping,
    fired,
    job' = Running,
    fired' = false,
    keep' = keep, queued' = queued, unread' = unread, held' = held,
    producer' = producer, closed' = closed, emitted' = emitted, endPending' = endPending,
    wakesThisWait' = wakesThisWait,
    unchangedPage,
    lastAction' = "resume",
  }

  /// The job's `run!` returned (its stream ended or failed): the job's
  /// final answer goes to the pump. It holds nothing.
  action finish: bool = all {
    job == Running,
    not(closed),
    job' = Finished,
    endPending' = true,
    keep' = keep, queued' = queued, unread' = unread, held' = held,
    producer' = producer, closed' = closed, emitted' = emitted, fired' = fired,
    wakesThisWait' = wakesThisWait,
    unchangedPage,
    lastAction' = "finish",
  }

  /// `Delivery::take`, in `Effects::poll`: only once the page has run every
  /// turn it was handed, so the last take's updates are read. A held update
  /// that now fits is let in and its job woken. Every queued update becomes
  /// a turn; the job's end, if it arrived, follows them.
  action take: bool = all {
    not(closed),
    turns.length() == 0,
    val admit = held >= 0 and K > queued.length()
    val q = if (admit) queued.append(held) else queued
    all {
      held' = if (admit) -1 else held,
      producer' = if (admit) PRunning else producer,
      fired' = if (admit and producer == PParked) true else fired,
      wakesThisWait' = if (admit and producer == PParked) wakesThisWait + 1 else wakesThisWait,
      queued' = List(),
      unread' = q.length(),
      // A finished job holds nothing, so its end follows every update.
      turns' = if (endPending) q.append(END) else q,
      endPending' = false,
    },
    keep' = keep, closed' = closed, job' = job, emitted' = emitted,
    page' = page, pageEnded' = pageEnded,
    deliveredAfterEnd' = deliveredAfterEnd, deliveredAfterClose' = deliveredAfterClose,
    lastAction' = "take",
  }

  /// The page runs one turn: its site sees one update, or the end.
  action runTurn: bool = all {
    turns.length() > 0,
    val t = turns.head()
    all {
      turns' = turns.tail(),
      page' = if (t == END) page else page.append(t),
      pageEnded' = (pageEnded or t == END),
      deliveredAfterEnd' = (deliveredAfterEnd or pageEnded),
      deliveredAfterClose' = (deliveredAfterClose or closed),
    },
    keep' = keep, queued' = queued, unread' = unread, held' = held,
    producer' = producer, closed' = closed, job' = job, emitted' = emitted,
    fired' = fired, endPending' = endPending, wakesThisWait' = wakesThisWait,
    lastAction' = "runTurn",
  }

  /// `Delivery::close`: the site is disposed. The engine drops the site's
  /// undelivered turns; the job is stopped (its latch fires `Stop`, so it
  /// never resumes).
  action close: bool = all {
    not(closed),
    not(pageEnded),
    closed' = true,
    queued' = List(),
    unread' = 0,
    held' = -1,
    producer' = PRunning,
    job' = if (job == Finished) Finished else Stopped,
    endPending' = false,
    turns' = List(),
    keep' = keep, emitted' = emitted, fired' = fired, wakesThisWait' = wakesThisWait,
    page' = page, pageEnded' = pageEnded,
    deliveredAfterEnd' = deliveredAfterEnd, deliveredAfterClose' = deliveredAfterClose,
    lastAction' = "close",
  }

  action step: bool = any {
    emit,
    arm,
    resume,
    finish,
    take,
    runTurn,
    close,
  }

  // =========================================================================
  // 5. Safety Invariants
  // =========================================================================

  /// The buffer is bounded: keeping every update, at most `K` queued or
  /// unread; keeping the latest, at most one queued.
  val invBounded: bool =
    if (keep == All) inFlight <= K else queued.length() <= 1

  /// Updates reach the page in the order they were emitted.
  val invInOrder: bool = increasing(page)

  /// Keeping every update, none is skipped.
  val invNoneLost: bool =
    keep == All implies page.indices().forall(i => page[i] == i)

  /// The end is the last thing the site sees, after every update the job
  /// emitted (keeping every update).
  val invEndLast: bool =
    not(deliveredAfterEnd)
    and (pageEnded and keep == All implies page.length() == emitted)

  /// A job whose held update was let in has a fire owed: no lost wake.
  val invNoLostWake: bool =
    (job == Sleeping and producer == PRunning and not(closed)) implies fired

  /// One wake per wait.
  val invOneWakePerWait: bool = wakesThisWait <= 1

  /// A held update belongs to a waiting producer, and only when keeping
  /// every update.
  val invHeldOnlyWhileWaiting: bool =
    (held >= 0) == (producer != PRunning)
    and (held >= 0 implies keep == All)

  /// Nothing reaches a disposed site.
  val invNothingAfterClose: bool =
    not(deliveredAfterClose)
    and (closed implies (queued.length() == 0 and held < 0 and turns.length() == 0))

  val allInvariants: bool = and {
    invBounded,
    invInOrder,
    invNoneLost,
    invEndLast,
    invNoLostWake,
    invOneWakePerWait,
    invHeldOnlyWhileWaiting,
    invNothingAfterClose,
  }

  // =========================================================================
  // 6. Witness Tests
  // =========================================================================

  /// Three paced updates arrive one turn each, in order, then the end.
  run pacedUpdatesThenEndTest =
    initKeeping(All)
      .then(emit).then(take).then(runTurn)
      .then(emit).then(take).then(runTurn)
      .then(emit).then(take).then(runTurn)
      .expect(page == List(0, 1, 2) and not(pageEnded) and allInvariants)
      .then(finish).then(take)
      .expect(turns == List(END) and allInvariants)
      .then(runTurn)
      .expect(pageEnded and page == List(0, 1, 2) and allInvariants)

  /// A slow page makes the producer wait; reading wakes it, once.
  run slowPageMakesProducerWaitTest =
    initKeeping(All)
      .then(emit).then(emit).then(emit)
      .expect(job == Holding and held == 2 and allInvariants)
      .then(arm)
      .expect(job == Sleeping and producer == PParked and not(fired) and allInvariants)
      .then(take)
      .expect(job == Sleeping and not(fired) and allInvariants)
      .then(runTurn).then(runTurn)
      .then(take)
      .expect(fired and held == -1 and turns == List(2) and allInvariants)
      .then(resume)
      .expect(job == Running and allInvariants)

  /// The page reads before the job arms its latch: arming finds the update
  /// let in and fires the latch itself.
  run takeBeforeArmIsNoLostWakeTest =
    initKeeping(All)
      .then(emit).then(emit).then(take).then(emit)
      .expect(job == Holding and allInvariants)
      .then(runTurn).then(runTurn).then(take)
      .expect(producer == PRunning and not(fired) and allInvariants)
      .then(arm)
      .expect(fired and allInvariants)
      .then(resume)
      .expect(job == Running and allInvariants)

  /// Disposing the site while the producer waits stops the job and drops
  /// what was buffered.
  run disposeStopsWaitingJobTest =
    initKeeping(All)
      .then(emit).then(emit).then(emit).then(arm)
      .then(close)
      .expect(job == Stopped and held == -1 and queued.length() == 0 and allInvariants)

  /// Keeping the latest, the producer never waits.
  run latestNeverWaitsTest =
    initKeeping(Latest)
      .then(emit).then(emit).then(emit).then(emit)
      .expect(job == Running and queued == List(3) and allInvariants)
      .then(take).then(runTurn).then(finish).then(take).then(runTurn)
      .expect(page == List(3) and pageEnded and allInvariants)
}

module stream_queue {
  type Load = { count: int, bytes: int }

  // One update always fits.
  pure def fits(most: int, mostBytes: int, unread: Load, wanted: int): bool =
    unread.count == 0 or (unread.count < most and unread.bytes + wanted <= mostBytes)
  pure def add(a: Load, b: Load): Load = { count: a.count + b.count, bytes: a.bytes + b.bytes }
}

// Capture-replay rules for `stream_delivery` (`host/src/effects/streams.rs`):
// - `full [update_len, q_count, q_bytes]`
// - `take [count, bytes]`
// - `finishReading [q_count, q_bytes, woke]`
// - `close []`
module stream_delivery_rules {
  import stream_queue.*
  const MOST: int
  const MOST_BYTES: int

  type Native = { queued: Load, reading: List[Load], wanted: int, closed: bool }
  var native: Native

  pure def encode(n: Native): List[int] = n.reading.foldl(
    List(MOST, MOST_BYTES, n.queued.count, n.queued.bytes, n.wanted, if (n.closed) 1 else 0),
    (flat, frame) => flat.append(frame.count).append(frame.bytes))
  action restore(data) = all {
    data[0] == MOST, data[1] == MOST_BYTES,
    native' = { queued: { count: data[2], bytes: data[3] }, wanted: data[4], closed: data[5] == 1,
      reading: range(0, (data.length() - 6) / 2).foldl(List(), (frames, i) =>
        frames.append({ count: data[6 + 2 * i], bytes: data[7 + 2 * i] })) },
  }
  def matches(data) = encode(native) == data

  pure def total(n: Native): Load = n.reading.foldl(n.queued, add)
  pure def bounded(n: Native): bool =
    total(n).count <= 1 or (total(n).count <= MOST and total(n).bytes <= MOST_BYTES)
  pure def grew(n: Native, count: int, bytes: int): bool = and {
    count >= n.queued.count, bytes >= n.queued.bytes,
    (n.wanted >= 0 or n.closed or count == n.queued.count) implies
      (count == n.queued.count and bytes == n.queued.bytes),
    bounded({ ...n, queued: { count: count, bytes: bytes } }),
  }
  pure def queued(n: Native, count: int, bytes: int): Native =
    { ...n, queued: { count: count, bytes: bytes } }

  action capture_full(args) = all {
    args.length() == 3,
    not(native.closed),
    args[0] >= 0 and args[0] <= MOST_BYTES,
    args[1] >= 0 and args[2] >= 0,
    if (args[1] == 0 and args[2] == 0)
      native' = { ...native, wanted: args[0] }
    else {
      val now = queued(native, args[1], args[2])
      all {
        native.wanted < 0,
        grew(native, args[1], args[2]),
        not(fits(MOST, MOST_BYTES, total(now), args[0])),
        native' = { ...now, wanted: args[0] },
      }
    },
  }
  action capture_take(args) = {
    val taken = { count: args[0], bytes: args[1] }
    val woke = native.wanted >= 0 and fits(MOST, MOST_BYTES, taken, native.wanted)
    all {
      args.length() == 2,
      not(native.closed),
      args[0] > 0 and args[0] <= MOST and args[1] >= 0 and args[1] <= MOST_BYTES,
      native' = { ...native, queued: { count: 0, bytes: 0 }, reading: List(taken), wanted: if (woke) -1 else native.wanted },
    }
  }
  action capture_finishReading(args) = {
    val rest = { ...queued(native, args[0], args[1]), reading: native.reading.tail() }
    val hasRoom = rest.wanted >= 0 and fits(MOST, MOST_BYTES, total(rest), rest.wanted)
    all { native.reading.length() > 0, grew(native, args[0], args[1]), (args[2] == 1) == hasRoom,
      native' = if (hasRoom) { ...rest, wanted: -1 } else rest }
  }
  action capture_close(args) = all {
    args == List(), not(native.closed),
    native' = { ...native, queued: { count: 0, bytes: 0 }, wanted: -1, closed: true },
  }
  action checkpoint = all { bounded(native), native' = native }
}
