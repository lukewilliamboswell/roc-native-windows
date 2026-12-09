// -*- mode: Bluespec; -*-

/**
 * Formal model of the I/O reactor's pure core: the crate `host-reactor`
 * (`host/crates/host-reactor`). One model, one crate.
 *
 * It checks two protocols:
 * - The register-against-wake latch (`host-reactor/src/wait.rs`): a job
 *   registers (`Armed`), may start an operation, yields; the scheduler fiber
 *   moves the latch `Armed -> Parked` in one compare-and-swap after the
 *   switch, which fails if a wake, the deadline or a stop fired first. A
 *   waker that fires a `Parked` latch owes the scheduler a hand-off of the
 *   job as ready. Tokens carry a sequence number, so a wake for an earlier
 *   registration is stale and changes nothing. Deadlines sit in a heap the
 *   reactor drives with a numeric clock (time arrives as a number).
 * - The ownership of operations in flight (`host/src/effects/reactor.rs`): each
 *   operation holds a reference on its resource's I/O state until its
 *   completion packet (cancelled or not) is dequeued; the reaper drops the
 *   resource's own reference; memory is freed only when no reference is
 *   left. Name lookups (`GetAddrInfoExW`) and process exits arrive through a
 *   bridge (a thread-pool wait whose callback posts to the port), modelled
 *   as an extra `bridgePost` step.
 *
 * The preemption side of the same protocol (fiber phases, the wait yield,
 * slots) is in `models/worker_preempt.qnt`; the scheduler's waiting and
 * ready sets are in `models/worker_scheduler.qnt`. Here the job is reduced
 * to the phases the latch needs.
 */
module host_reactor {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// Job attempts (`wait::AttemptKey`).
  pure val ATTEMPTS: Set[int] = Set(1, 2)

  /// Registrations per attempt (`WaitToken.seq`), from 1.
  pure val SEQ_MAX: int = 2

  /// Operations; operation `o` belongs to attempt `o`.
  pure val OPS: Set[int] = Set(1, 2)

  /// The reactor's clock bound (`time::Nanos`, abstract ticks).
  pure val CLOCK_MAX: int = 4

  /// Deadline offsets a registration may ask for.
  pure val DELTAS: Set[int] = Set(1, 2)

  /// `wait::WakeCause`, plus the stop of `wait::FireCause`.
  type Cause =
    | CauseReady
    | CauseDeadline
    | CauseStop

  /// `wait::LatchState`, with `Idle` for "no registration outstanding".
  type Latch =
    | Idle
    | Armed
    | Parked
    | Fired(Cause)

  /// What the latch needs to know about the job.
  type JobPhase =
    | Running    // executing; may register, start an operation, park
    | Yielded    // called `park`, switched to the scheduler fiber, before `parkCas`
    | Waiting    // parked: holds no slot
    | Ready      // handed to the scheduler as ready; awaiting re-admission
    | Stopped    // claimed by a stop and handed to the reaper; never resumed

  /// Source of an operation's completion (`host/src/effects/reactor.rs`).
  type Source =
    | Overlapped
    | NameLookup
    | ProcessExit

  /// Phase of an operation in flight, with `OpNone` for "not started".
  type OpPhase =
    | OpNone
    | InFlight
    | CancelRequested
    | Completed

  /// A deadline heap entry.
  type HeapEntry = { attempt: int, seq: int, at: int }

  // =========================================================================
  // 2. State Variables
  // =========================================================================

  /// The job side.
  var jobPhase: int -> JobPhase
  /// The attempt's current registration number (`WaitToken.seq`), 0 = none yet.
  var seq: int -> int
  /// The current registration's latch.
  var latch: int -> Latch
  /// Whether the current registration asked for a deadline.
  var hasDeadline: int -> bool
  /// The cause the job resumed with last (for witness tests).
  var resumedWith: int -> Cause

  /// The reactor's deadline heap and clock.
  var heap: Set[HeapEntry]
  var clock: int

  /// Attempts whose `Parked` latch was fired by a waker that has not yet
  /// handed them to the scheduler (`FiberEvent::Woken`).
  var handOffOwed: Set[int]

  /// Operations in flight.
  var opPhase: int -> OpPhase
  var opSource: int -> Source
  /// The registration the operation's completion wakes.
  var opSeq: int -> int
  /// The kernel may still write to the operation's `OVERLAPPED` and buffer.
  var kernelOwns: int -> bool
  /// The bridge's event fired but its callback has not posted yet.
  var bridgeSignalled: int -> bool
  /// A completion packet is queued on the port.
  var packetQueued: int -> bool

  /// The resource's I/O state, per attempt.
  var resourceRef: int -> bool
  var memoryFreed: int -> bool

  /// Ghost observers.
  var fireCount: int -> int
  var staleWakeChanged: bool
  var freedWhileKernelOwns: bool
  var completionAfterFree: bool
  var resumedWithoutFire: bool
  var lastAction: str

  // =========================================================================
  // 3. Pure Helpers
  // =========================================================================

  pure def isOutstanding(l: Latch): bool = l == Armed or l == Parked

  /// References on attempt `a`'s I/O state: its own, plus each operation
  /// whose completion has not been dequeued.
  def refs(a: int): int =
    (if (resourceRef.get(a)) 1 else 0)
    + OPS.filter(o => o == a and (opPhase.get(o) == InFlight or opPhase.get(o) == CancelRequested)).size()

  /// Fire a latch with `c` if it is outstanding.
  pure def fireOf(l: Latch, c: Cause): Latch = if (isOutstanding(l)) Fired(c) else l

  // =========================================================================
  // 4. Actions
  // =========================================================================

  action init: bool = all {
    jobPhase' = ATTEMPTS.mapBy(_ => Running),
    seq' = ATTEMPTS.mapBy(_ => 0),
    latch' = ATTEMPTS.mapBy(_ => Idle),
    hasDeadline' = ATTEMPTS.mapBy(_ => false),
    resumedWith' = ATTEMPTS.mapBy(_ => CauseStop),
    heap' = Set(),
    clock' = 0,
    handOffOwed' = Set(),
    opPhase' = OPS.mapBy(_ => OpNone),
    opSource' = OPS.mapBy(_ => Overlapped),
    opSeq' = OPS.mapBy(_ => 0),
    kernelOwns' = OPS.mapBy(_ => false),
    bridgeSignalled' = OPS.mapBy(_ => false),
    packetQueued' = OPS.mapBy(_ => false),
    resourceRef' = ATTEMPTS.mapBy(_ => true),
    memoryFreed' = ATTEMPTS.mapBy(_ => false),
    fireCount' = ATTEMPTS.mapBy(_ => 0),
    staleWakeChanged' = false,
    freedWhileKernelOwns' = false,
    completionAfterFree' = false,
    resumedWithoutFire' = false,
    lastAction' = "init",
  }

  action unchangedOps: bool = all {
    opPhase' = opPhase,
    opSource' = opSource,
    opSeq' = opSeq,
    kernelOwns' = kernelOwns,
    bridgeSignalled' = bridgeSignalled,
    packetQueued' = packetQueued,
    resourceRef' = resourceRef,
    memoryFreed' = memoryFreed,
    freedWhileKernelOwns' = freedWhileKernelOwns,
    completionAfterFree' = completionAfterFree,
  }

  // --- 4a. The latch (`wait.rs`) ------------------------------------------

  /// Register a wait (`Latch::arm`): arm a new registration, with an optional
  /// deadline pushed on the heap.
  action register(a: int, withDeadline: bool, delta: int): bool = all {
    jobPhase.get(a) == Running,
    latch.get(a) == Idle,
    seq.get(a) < SEQ_MAX,
    val s = seq.get(a) + 1
    all {
      seq' = seq.put(a, s),
      latch' = latch.put(a, Armed),
      hasDeadline' = hasDeadline.put(a, withDeadline),
      heap' = if (withDeadline) heap.union(Set({ attempt: a, seq: s, at: clock + delta })) else heap,
      fireCount' = fireCount.put(a, 0),
    },
    jobPhase' = jobPhase,
    resumedWith' = resumedWith,
    clock' = clock,
    handOffOwed' = handOffOwed,
    staleWakeChanged' = staleWakeChanged,
    resumedWithoutFire' = resumedWithoutFire,
    unchangedOps,
    lastAction' = "register",
  }

  /// Park the calling job (`preempt::wait_park`): the job yields to its scheduler fiber.
  action parkYield(a: int): bool = all {
    jobPhase.get(a) == Running,
    latch.get(a) != Idle,
    jobPhase' = jobPhase.put(a, Yielded),
    seq' = seq, latch' = latch, hasDeadline' = hasDeadline, resumedWith' = resumedWith,
    heap' = heap, clock' = clock, handOffOwed' = handOffOwed,
    fireCount' = fireCount, staleWakeChanged' = staleWakeChanged, resumedWithoutFire' = resumedWithoutFire,
    unchangedOps,
    lastAction' = "parkYield",
  }

  /// The scheduler fiber's compare-and-swap `Armed -> Parked` after the
  /// switch. If the latch already fired, the job resumes at once (wake or
  /// deadline) or is claimed (stop).
  action parkCas(a: int): bool = all {
    jobPhase.get(a) == Yielded,
    match latch.get(a) {
      | Armed => all {
          latch' = latch.put(a, Parked),
          jobPhase' = jobPhase.put(a, Waiting),
          resumedWith' = resumedWith,
        }
      | Fired(c) =>
          if (c == CauseStop) all {
            latch' = latch,
            jobPhase' = jobPhase.put(a, Stopped),
            resumedWith' = resumedWith,
          } else all {
            latch' = latch.put(a, Idle),
            jobPhase' = jobPhase.put(a, Running),
            resumedWith' = resumedWith.put(a, c),
          }
      | _ => all { false, latch' = latch, jobPhase' = jobPhase, resumedWith' = resumedWith }
    },
    seq' = seq, hasDeadline' = hasDeadline,
    heap' = heap, clock' = clock, handOffOwed' = handOffOwed,
    fireCount' = fireCount, staleWakeChanged' = staleWakeChanged, resumedWithoutFire' = resumedWithoutFire,
    unchangedOps,
    lastAction' = "parkCas",
  }

  /// Wake a token (`Latch::fire`): fire the latch if `s` names the current,
  /// outstanding registration; otherwise nothing changes.
  action wake(a: int, s: int): bool = all {
    s >= 1, s <= SEQ_MAX,
    val current = s == seq.get(a) and isOutstanding(latch.get(a))
    val wasParked = latch.get(a) == Parked
    all {
      latch' = if (current) latch.put(a, Fired(CauseReady)) else latch,
      handOffOwed' = if (current and wasParked) handOffOwed.union(Set(a)) else handOffOwed,
      fireCount' = if (current) fireCount.put(a, fireCount.get(a) + 1) else fireCount,
      staleWakeChanged' = (staleWakeChanged or (s != seq.get(a) and current)),
    },
    jobPhase' = jobPhase, seq' = seq, hasDeadline' = hasDeadline, resumedWith' = resumedWith,
    heap' = heap, clock' = clock, resumedWithoutFire' = resumedWithoutFire,
    unchangedOps,
    lastAction' = "wake",
  }

  /// The waker that fired a `Parked` latch takes the scheduler's lock and
  /// hands the job over as ready (`FiberEvent::Woken`). A job stopped in
  /// between is not revived.
  action handOff(a: int): bool = all {
    a.in(handOffOwed),
    handOffOwed' = handOffOwed.exclude(Set(a)),
    jobPhase' = if (jobPhase.get(a) == Waiting) jobPhase.put(a, Ready) else jobPhase,
    seq' = seq, latch' = latch, hasDeadline' = hasDeadline, resumedWith' = resumedWith,
    heap' = heap, clock' = clock,
    fireCount' = fireCount, staleWakeChanged' = staleWakeChanged, resumedWithoutFire' = resumedWithoutFire,
    unchangedOps,
    lastAction' = "handOff",
  }

  /// Re-admission: the ready job resumes on a slot with its fire cause.
  action resume(a: int): bool = all {
    jobPhase.get(a) == Ready,
    jobPhase' = jobPhase.put(a, Running),
    latch' = latch.put(a, Idle),
    resumedWith' = match latch.get(a) { | Fired(c) => resumedWith.put(a, c) | _ => resumedWith },
    resumedWithoutFire' = (resumedWithoutFire or not(match latch.get(a) { | Fired(_) => true | _ => false })),
    seq' = seq, hasDeadline' = hasDeadline,
    heap' = heap, clock' = clock, handOffOwed' = handOffOwed,
    fireCount' = fireCount, staleWakeChanged' = staleWakeChanged,
    unchangedOps,
    lastAction' = "resume",
  }

  /// The reactor's clock advances (the shell reads its clock and passes it in).
  action tick: bool = all {
    clock < CLOCK_MAX,
    clock' = clock + 1,
    jobPhase' = jobPhase, seq' = seq, latch' = latch, hasDeadline' = hasDeadline, resumedWith' = resumedWith,
    heap' = heap, handOffOwed' = handOffOwed,
    fireCount' = fireCount, staleWakeChanged' = staleWakeChanged, resumedWithoutFire' = resumedWithoutFire,
    unchangedOps,
    lastAction' = "tick",
  }

  /// The reactor pops a due heap entry. A stale entry (earlier registration,
  /// or a latch that already fired) is dropped with no effect.
  action deadlineFire(e: HeapEntry): bool = all {
    e.in(heap),
    e.at <= clock,
    val a = e.attempt
    val current = e.seq == seq.get(a) and isOutstanding(latch.get(a))
    val wasParked = latch.get(a) == Parked
    all {
      heap' = heap.exclude(Set(e)),
      latch' = if (current) latch.put(a, Fired(CauseDeadline)) else latch,
      handOffOwed' = if (current and wasParked) handOffOwed.union(Set(a)) else handOffOwed,
      fireCount' = if (current) fireCount.put(a, fireCount.get(a) + 1) else fireCount,
    },
    jobPhase' = jobPhase, seq' = seq, hasDeadline' = hasDeadline, resumedWith' = resumedWith,
    clock' = clock,
    staleWakeChanged' = staleWakeChanged, resumedWithoutFire' = resumedWithoutFire,
    unchangedOps,
    lastAction' = "deadlineFire",
  }

  /// The reaper tears a stopped attempt down and asks the reactor to drop
  /// its deadline entries (`DeadlineHeap::cancel`), so a cancel-heavy load
  /// does not keep them until they fall due. Only a stopped attempt's: its
  /// latch fired with `Stop`, so no entry it drops could still fire a
  /// registration that needs it.
  action deadlineCancel(a: int): bool = all {
    jobPhase.get(a) == Stopped,
    heap.exists(e => e.attempt == a),
    heap' = heap.filter(e => e.attempt != a),
    jobPhase' = jobPhase, seq' = seq, latch' = latch, hasDeadline' = hasDeadline,
    resumedWith' = resumedWith, clock' = clock, handOffOwed' = handOffOwed,
    fireCount' = fireCount, staleWakeChanged' = staleWakeChanged, resumedWithoutFire' = resumedWithoutFire,
    unchangedOps,
    lastAction' = "deadlineCancel",
  }

  /// A stop (cancel, timeout, shutdown). An outstanding latch fires with
  /// `Stop`. A job that is not on its fiber (waiting or ready) is claimed at
  /// once; a running or yielded job stops at its next safe point, modelled
  /// at `parkCas` for a yielded job and here for a running one.
  action stop(a: int): bool = all {
    jobPhase.get(a) != Stopped,
    val l = latch.get(a)
    val fires = isOutstanding(l)
    all {
      latch' = latch.put(a, fireOf(l, CauseStop)),
      fireCount' = if (fires) fireCount.put(a, fireCount.get(a) + 1) else fireCount,
      jobPhase' = if (jobPhase.get(a) == Yielded and fires) jobPhase else jobPhase.put(a, Stopped),
    },
    seq' = seq, hasDeadline' = hasDeadline, resumedWith' = resumedWith,
    heap' = heap, clock' = clock, handOffOwed' = handOffOwed,
    staleWakeChanged' = staleWakeChanged, resumedWithoutFire' = resumedWithoutFire,
    unchangedOps,
    lastAction' = "stop",
  }

  // --- 4b. Operations in flight (`host/src/effects/reactor.rs`) -------------

  action unchangedLatch: bool = all {
    jobPhase' = jobPhase, seq' = seq, latch' = latch, hasDeadline' = hasDeadline, resumedWith' = resumedWith,
    heap' = heap, clock' = clock, handOffOwed' = handOffOwed,
    fireCount' = fireCount, staleWakeChanged' = staleWakeChanged, resumedWithoutFire' = resumedWithoutFire,
  }

  /// The job starts an operation between `register` and `park`, with the
  /// token as its completion key.
  action startOp(o: int, src: Source): bool = all {
    val a = o
    all {
      jobPhase.get(a) == Running,
      latch.get(a) == Armed,
      resourceRef.get(a),
      opPhase.get(o) == OpNone,
      opPhase' = opPhase.put(o, InFlight),
      opSource' = opSource.put(o, src),
      opSeq' = opSeq.put(o, seq.get(a)),
      kernelOwns' = kernelOwns.put(o, true),
    },
    bridgeSignalled' = bridgeSignalled, packetQueued' = packetQueued,
    resourceRef' = resourceRef, memoryFreed' = memoryFreed,
    freedWhileKernelOwns' = freedWhileKernelOwns, completionAfterFree' = completionAfterFree,
    unchangedLatch,
    lastAction' = "startOp",
  }

  /// Request cancellation: `CancelIoEx`, `GetAddrInfoExCancel`, or
  /// clearing the process wait. The completion still arrives later.
  action requestCancel(o: int): bool = all {
    opPhase.get(o) == InFlight,
    jobPhase.get(o) == Stopped or match latch.get(o) { | Fired(_) => true | _ => false },
    opPhase' = opPhase.put(o, CancelRequested),
    opSource' = opSource, opSeq' = opSeq, kernelOwns' = kernelOwns,
    bridgeSignalled' = bridgeSignalled, packetQueued' = packetQueued,
    resourceRef' = resourceRef, memoryFreed' = memoryFreed,
    freedWhileKernelOwns' = freedWhileKernelOwns, completionAfterFree' = completionAfterFree,
    unchangedLatch,
    lastAction' = "requestCancel",
  }

  /// The kernel finishes with the operation (done, failed or cancelled). An
  /// overlapped call queues its packet; a bridged one signals its event.
  action kernelDone(o: int): bool = all {
    kernelOwns.get(o),
    kernelOwns' = kernelOwns.put(o, false),
    packetQueued' = if (opSource.get(o) == Overlapped) packetQueued.put(o, true) else packetQueued,
    bridgeSignalled' = if (opSource.get(o) == Overlapped) bridgeSignalled else bridgeSignalled.put(o, true),
    opPhase' = opPhase, opSource' = opSource, opSeq' = opSeq,
    resourceRef' = resourceRef, memoryFreed' = memoryFreed,
    freedWhileKernelOwns' = freedWhileKernelOwns, completionAfterFree' = completionAfterFree,
    unchangedLatch,
    lastAction' = "kernelDone",
  }

  /// The bridge's thread-pool wait callback posts to the port.
  action bridgePost(o: int): bool = all {
    bridgeSignalled.get(o),
    bridgeSignalled' = bridgeSignalled.put(o, false),
    packetQueued' = packetQueued.put(o, true),
    opPhase' = opPhase, opSource' = opSource, opSeq' = opSeq, kernelOwns' = kernelOwns,
    resourceRef' = resourceRef, memoryFreed' = memoryFreed,
    freedWhileKernelOwns' = freedWhileKernelOwns, completionAfterFree' = completionAfterFree,
    unchangedLatch,
    lastAction' = "bridgePost",
  }

  /// The reactor dequeues the packet: the operation's reference is released;
  /// if its registration is still current and outstanding, its latch fires;
  /// otherwise only the reference goes.
  action completionArrives(o: int): bool = all {
    packetQueued.get(o),
    val a = o
    val current = jobPhase.get(a) != Stopped and opSeq.get(o) == seq.get(a) and isOutstanding(latch.get(a))
    val wasParked = latch.get(a) == Parked
    all {
      packetQueued' = packetQueued.put(o, false),
      opPhase' = opPhase.put(o, Completed),
      completionAfterFree' = (completionAfterFree or memoryFreed.get(a)),
      latch' = if (current) latch.put(a, Fired(CauseReady)) else latch,
      handOffOwed' = if (current and wasParked) handOffOwed.union(Set(a)) else handOffOwed,
      fireCount' = if (current) fireCount.put(a, fireCount.get(a) + 1) else fireCount,
    },
    opSource' = opSource, opSeq' = opSeq, kernelOwns' = kernelOwns,
    bridgeSignalled' = bridgeSignalled,
    resourceRef' = resourceRef, memoryFreed' = memoryFreed,
    freedWhileKernelOwns' = freedWhileKernelOwns,
    jobPhase' = jobPhase, seq' = seq, hasDeadline' = hasDeadline, resumedWith' = resumedWith,
    heap' = heap, clock' = clock,
    staleWakeChanged' = staleWakeChanged, resumedWithoutFire' = resumedWithoutFire,
    lastAction' = "completionArrives",
  }

  /// The reaper drops the resource's own reference after a stop. It frees
  /// nothing an operation still points at.
  action reaperDropResource(a: int): bool = all {
    jobPhase.get(a) == Stopped,
    resourceRef.get(a),
    resourceRef' = resourceRef.put(a, false),
    opPhase' = opPhase, opSource' = opSource, opSeq' = opSeq, kernelOwns' = kernelOwns,
    bridgeSignalled' = bridgeSignalled, packetQueued' = packetQueued, memoryFreed' = memoryFreed,
    freedWhileKernelOwns' = freedWhileKernelOwns, completionAfterFree' = completionAfterFree,
    unchangedLatch,
    lastAction' = "reaperDropResource",
  }

  /// Whoever drops the last reference frees the I/O state's memory.
  action freeMemory(a: int): bool = all {
    not(memoryFreed.get(a)),
    not(resourceRef.get(a)),
    refs(a) == 0,
    memoryFreed' = memoryFreed.put(a, true),
    freedWhileKernelOwns' = (freedWhileKernelOwns or OPS.exists(o => o == a and kernelOwns.get(o))),
    opPhase' = opPhase, opSource' = opSource, opSeq' = opSeq, kernelOwns' = kernelOwns,
    bridgeSignalled' = bridgeSignalled, packetQueued' = packetQueued, resourceRef' = resourceRef,
    completionAfterFree' = completionAfterFree,
    unchangedLatch,
    lastAction' = "freeMemory",
  }

  // --- 4c. Step ---------------------------------------------------------------

  action latchStep: bool = {
    nondet a = ATTEMPTS.oneOf()
    nondet s = 1.to(SEQ_MAX).oneOf()
    nondet d = DELTAS.oneOf()
    nondet withDeadline = Set(true, false).oneOf()
    any {
      register(a, withDeadline, d),
      parkYield(a),
      parkCas(a),
      wake(a, s),
      handOff(a),
      resume(a),
      stop(a),
    }
  }

  action reactorStep: bool = any {
    tick,
    { nondet e = heap.oneOf(); deadlineFire(e) },
    { nondet a = ATTEMPTS.oneOf(); deadlineCancel(a) },
  }

  action opStep: bool = {
    nondet o = OPS.oneOf()
    nondet src = Set(Overlapped, NameLookup, ProcessExit).oneOf()
    any {
      startOp(o, src),
      requestCancel(o),
      kernelDone(o),
      bridgePost(o),
      completionArrives(o),
      reaperDropResource(o),
      freeMemory(o),
    }
  }

  action step: bool = any {
    latchStep,
    reactorStep,
    opStep,
  }

  // =========================================================================
  // 5. Safety Invariants
  // =========================================================================

  /// No lost wake: a waiting job's latch is either still parked (a future
  /// wake, deadline or stop will fire it) or fired by a waker that still owes
  /// the scheduler the hand-off. A `Parked` latch always means a waiting job.
  val invNoLostWake: bool = ATTEMPTS.forall(a => and {
    jobPhase.get(a) == Waiting implies (
      latch.get(a) == Parked or (a.in(handOffOwed) and latch.get(a) != Fired(CauseStop))
    ),
    latch.get(a) == Parked implies jobPhase.get(a) == Waiting,
    jobPhase.get(a) == Ready implies match latch.get(a) { | Fired(c) => c != CauseStop | _ => false },
    not(resumedWithoutFire),
  })

  /// Exactly one fire per registration.
  val invOneFirePerRegistration: bool = ATTEMPTS.forall(a => and {
    fireCount.get(a) <= 1,
    isOutstanding(latch.get(a)) implies fireCount.get(a) == 0,
  })

  /// A wake for an earlier registration changes nothing.
  val invStaleWakeHarmless: bool = not(staleWakeChanged)

  /// Every heap entry names a registration that exists; an outstanding
  /// registration that asked for a deadline still has its entry.
  val invDeadlineHeapConsistent: bool = and {
    heap.forall(e => e.seq >= 1 and e.seq <= seq.get(e.attempt)),
    ATTEMPTS.forall(a =>
      (isOutstanding(latch.get(a)) and hasDeadline.get(a))
        implies heap.exists(e => e.attempt == a and e.seq == seq.get(a))
    ),
  }

  /// Memory is never freed while the kernel may still write to it.
  val invNoFreeBeforeCompletion: bool = and {
    not(freedWhileKernelOwns),
    ATTEMPTS.forall(a => memoryFreed.get(a) implies OPS.forall(o => o != a or (opPhase.get(o) == OpNone or opPhase.get(o) == Completed))),
  }

  /// No completion is dequeued for memory already freed.
  val invNoCompletionAfterFree: bool = not(completionAfterFree)

  val allInvariants: bool = and {
    invNoLostWake,
    invOneFirePerRegistration,
    invStaleWakeHarmless,
    invDeadlineHeapConsistent,
    invNoFreeBeforeCompletion,
    invNoCompletionAfterFree,
  }

  // =========================================================================
  // 6. Witness Tests
  // =========================================================================

  /// A wake that arrives before the yield latches; the scheduler fiber's
  /// compare-and-swap fails and the job resumes at once, never waiting.
  run earlyWakeLatchesAndResumesTest =
    init
      .then(register(1, false, 1))
      .then(startOp(1, Overlapped))
      .then(kernelDone(1))
      .then(completionArrives(1))
      .expect(latch.get(1) == Fired(CauseReady) and allInvariants)
      .then(parkYield(1))
      .then(parkCas(1))
      .expect(jobPhase.get(1) == Running and resumedWith.get(1) == CauseReady and latch.get(1) == Idle and allInvariants)

  /// A wake and the deadline race for a parked job: the first fires, the
  /// second is a no-op, and the job resumes once with the winner's cause.
  run wakeVersusDeadlineRaceTest =
    init
      .then(register(1, true, 1))
      .then(parkYield(1))
      .then(parkCas(1))
      .expect(jobPhase.get(1) == Waiting and allInvariants)
      .then(tick)
      .then(deadlineFire({ attempt: 1, seq: 1, at: 1 }))
      .expect(latch.get(1) == Fired(CauseDeadline) and 1.in(handOffOwed) and allInvariants)
      .then(wake(1, 1))
      .expect(latch.get(1) == Fired(CauseDeadline) and fireCount.get(1) == 1 and allInvariants)
      .then(handOff(1))
      .then(resume(1))
      .expect(jobPhase.get(1) == Running and resumedWith.get(1) == CauseDeadline and allInvariants)

  /// A stop claims a waiting job; the operation's late completion only
  /// releases its reference; memory is freed after the completion.
  run stopThenLateCompletionReleasesOnlyTest =
    init
      .then(register(1, false, 1))
      .then(startOp(1, NameLookup))
      .then(parkYield(1))
      .then(parkCas(1))
      .then(stop(1))
      .expect(jobPhase.get(1) == Stopped and latch.get(1) == Fired(CauseStop) and allInvariants)
      .then(requestCancel(1))
      .then(reaperDropResource(1))
      .expect(refs(1) == 1 and allInvariants)
      .then(kernelDone(1))
      .then(bridgePost(1))
      .then(completionArrives(1))
      .expect(jobPhase.get(1) == Stopped and not(1.in(handOffOwed)) and refs(1) == 0 and allInvariants)
      .then(freeMemory(1))
      .expect(memoryFreed.get(1) and allInvariants)

  /// Cancel, then the cancelled completion, then the free: in that order.
  run cancelThenCompletionThenFreeTest =
    init
      .then(register(2, false, 1))
      .then(startOp(2, ProcessExit))
      .then(stop(2))
      .then(requestCancel(2))
      .then(reaperDropResource(2))
      .expect(refs(2) == 1 and not(memoryFreed.get(2)) and allInvariants)
      .then(kernelDone(2))
      .then(bridgePost(2))
      .then(completionArrives(2))
      .then(freeMemory(2))
      .expect(memoryFreed.get(2) and allInvariants)

  /// A stopped sleeper's deadline entry is dropped at teardown, long before
  /// it falls due.
  run stopCancelsDeadlineTest =
    init
      .then(register(1, true, 2))
      .then(parkYield(1))
      .then(parkCas(1))
      .then(stop(1))
      .expect(jobPhase.get(1) == Stopped and heap.size() == 1 and allInvariants)
      .then(deadlineCancel(1))
      .expect(heap.size() == 0 and allInvariants)

  /// A wake for an earlier registration does nothing to the current one.
  run staleTokenWakeTest =
    init
      .then(register(1, false, 1))
      .then(wake(1, 1))
      .then(parkYield(1))
      .then(parkCas(1))
      .then(register(1, false, 1))
      .then(parkYield(1))
      .then(parkCas(1))
      .expect(seq.get(1) == 2 and jobPhase.get(1) == Waiting and allInvariants)
      .then(wake(1, 1))
      .expect(latch.get(1) == Parked and jobPhase.get(1) == Waiting and allInvariants)
      .then(wake(1, 2))
      .then(handOff(1))
      .expect(jobPhase.get(1) == Ready and allInvariants)
}
