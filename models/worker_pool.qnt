// The worker pool. WorkerSchedule in host/core/WorkerSchedule.swift is the
// part named Pool: it runs on the main actor and returns commands. The rest
// is what it cannot see, a coroutine for each worker and what they posted.
// A worker's step and the main actor's can come in any order.
//
// The coroutines share 2 * limit + 2 executor threads. A job that waits in a
// hosted function is parked: it holds no executor, and its worker leaves its
// place in the pool to another. So does one that has run past its slice: from then
// on it has a thread only while it is among the oldest. The line for a thread, and
// that nobody waits in it for a job that was asked for later, are in worker_turns.qnt.
//
// No start takes the jobs of one task that have begun and are not parked above the
// limit. So what they hold in memory does not grow with the queue. Jobs that wait and then
// wake can take a task above it, and nothing more of that task starts until it is below.
//
// The limit is state, as it is in Swift. Quint's TypeScript backend mixes up
// two instances of a nested module that differ in a constant, and captures
// checked together can have pools of different sizes.
module worker_pool_machine {
  // A job without a worker is waiting. Key 0 is a job without a preparation.
  // One that is `first` goes before those that are not, because a quit waits for it.
  type Job = { task: int, key: int, first: bool, finish: bool, finishing: bool, worker: int }
  // Wait is that of its order: 0 before its first wait, 1 while parked, 2 while parked
  // in a pool that has no room for one more, 3 once it has waited and runs, and 4 once
  // it has run past its slice. Each order and each wake begins a new turn.
  type Worker = { job: int, key: int, forgetting: bool, wait: int, turn: int }
  // Mode is "work", "prepare" or "ask" for a job, or "start", "forget", "stop".
  // An order carries its turn, so the pool and the worker never count apart.
  type Command = { mode: str, worker: int, job: int, turn: int }
  type Counts = { started: int, answered: int, lost: int, stopped: int, timedOut: int, dropped: int, retired: int }
  type Pool = {
    limit: int, cap: int,
    // Whether a job gives way after its slice. It does not on every Mac.
    slices: bool,
    jobs: int -> Job, queue: List[int], workers: int -> Worker,
    idle: List[int], holders: List[int], revoked: Set[int],
    // Stopped workers whose coroutine has not ended.
    leaving: int,
    counts: Counts, closed: bool, out: Set[Command],
  }

  pure def fresh(limit: int, cap: int, slices: bool): Pool = {
    limit: limit, cap: cap, slices: slices, jobs: Map(), queue: List(), workers: Map(), idle: List(), holders: List(), revoked: Set(),
    counts: { started: 0, answered: 0, lost: 0, stopped: 0, timedOut: 0, dropped: 0, retired: 0 },
    leaving: 0, closed: false, out: Set(),
  }

  pure def mapRemove(entries, key) = entries.keys().exclude(Set(key)).mapBy(k => entries.get(k))
  pure def without(list: List[int], n: int): List[int] = list.select(x => x != n)
  pure def isWaiting(p: Pool, j: int): bool = p.jobs.keys().contains(j) and p.jobs.get(j).worker == 0
  pure def holdersOf(p: Pool, key: int): Set[int] =
    p.workers.keys().filter(w => key != 0 and p.workers.get(w).key == key)
  pure def wanted(p: Pool, key: int): bool =
    p.queue.indices().exists(i => p.jobs.get(p.queue[i]).key == key)
  pure def emit(p: Pool, mode: str, w: int, j: int): Pool =
    { ...p, out: p.out.union(Set({ mode: mode, worker: w, job: j, turn: if (w.in(p.workers.keys())) p.workers.get(w).turn else 0 })) }
  // A key is forgotten with its last job and holder.
  pure def tidy(p: Pool): Pool =
    { ...p, revoked: p.revoked.filter(key => wanted(p, key) or holdersOf(p, key).size() > 0) }

  pure def inWait(p: Pool, wait: int): Set[int] =
    p.workers.keys().filter(w => p.workers.get(w).job != 0 and p.workers.get(w).wait == wait)
  pure def lettingGo(p: Pool): Set[int] =
    p.workers.keys().filter(w => p.workers.get(w).forgetting and p.workers.get(w).wait != 4)
  // The workers and the jobs that count towards the limit. One that lets a state go
  // leaves its place after its slice as a job does.
  pure def active(p: Pool): int = p.workers.keys().filter(w => not(p.workers.get(w).wait.in(Set(1, 4)))).size()
  pure def runnable(p: Pool): int = p.jobs.keys().size() - p.queue.length() - inWait(p, 1).size()
  // Above the limit a job starts only when each one before it has had its first
  // slice, has waited or is over. So short jobs start nothing extra, and a waiting
  // job is held up neither by long ones nor by those that wake again and again.
  // Where no job gives way, one that computes may keep its thread for good. So no more
  // than one starts above the limit, and all that may compute leave a thread free.
  pure def mayStart(p: Pool): bool = and {
    if (p.slices) inWait(p, 0).size() + p.leaving < 2 * p.limit + 1
      else inWait(p, 0).union(inWait(p, 3)).union(lettingGo(p)).size() + p.leaving < 2 * p.limit + 1,
    runnable(p) < p.limit or inWait(p, 0) == Set() and (p.slices or runnable(p) < p.limit + 1),
  }
  // The jobs that hold up one of this task. A quit waits for one that goes first, so
  // only others that go first count for that one.
  pure def begun(p: Pool, task: int, first: bool): Set[int] = p.jobs.keys().filter(j => {
    val job = p.jobs.get(j)
    job.task == task and (job.first or not(first)) and job.worker != 0 and p.workers.get(job.worker).wait != 1
  })
  pure def isFull(p: Pool, j: int): bool = begun(p, p.jobs.get(j).task, p.jobs.get(j).first).size() >= p.limit
  // The workers that hold a state which no job waits for, the longest idle first.
  pure def unwanted(p: Pool): List[int] = p.holders.select(w => not(wanted(p, p.workers.get(w).key)))
  // Above the limit, a worker without a job goes, unless one waits for its
  // state.
  pure def trimmed(p: Pool): Pool = tidy(p.workers.keys().fold(p, (q, _) => {
    val victim = if (active(q) <= q.limit) 0
      else if (q.idle.length() > 0) q.idle[q.idle.length() - 1]
      else if (unwanted(q).length() > 0) unwanted(q)[0]
      else 0
    if (victim == 0) q
    else emit({ ...q, workers: q.workers.mapRemove(victim), idle: without(q.idle, victim),
      holders: without(q.holders, victim), leaving: q.leaving + 1,
      counts: { ...q.counts, retired: q.counts.retired + 1 } }, "stop", victim, 0)
  }))

  pure def give(p: Pool, w: int, j: int, mode: str): Pool = {
    val before = p.workers.get(w)
    val key = if (mode == "prepare") p.jobs.get(j).key else before.key
    emit({
      ...p, jobs: p.jobs.setBy(j, job => { ...job, worker: w }), queue: without(p.queue, j),
      workers: p.workers.set(w, { ...before, job: j, key: key, wait: 0, turn: before.turn + 1 }),
      idle: without(p.idle, w), holders: without(p.holders, w),
    }, mode, w, j)
  }

  // Whether it matters to the pool that a job begins or ends a wait. A place
  // can come free for a job in the queue, and a woken job can take the pool
  // above its limit while a worker has nothing to do.
  pure def heeds(p: Pool): bool = or {
    p.queue.length() > 0,
    p.workers.keys().size() > p.limit and p.workers.keys().exists(w => p.workers.get(w).job == 0),
  }

  // Each job in the order in which it was asked for, but those of a full task wait. It goes to the worker that holds
  // its state, and waits while that one is busy. A job without a held state gets a free
  // worker, or one whose state no job waits for. Otherwise it gets a new worker.
  pure def placed(p: Pool, j: int): Pool = {
    val key = p.jobs.get(j).key
    val holders = holdersOf(p, key)
    val mode = if (key == 0) "work" else "prepare"
    if (not(mayStart(p)) or isFull(p, j)) p
    else if (holders != Set()) holders.fold(p, (q, w) => if (p.workers.get(w).job == 0) give(q, w, j, "ask") else q)
    else if (p.idle.length() > 0) give(p, p.idle[p.idle.length() - 1], j, mode)
    else if (active(p) >= p.limit and unwanted(p).length() > 0) give(p, unwanted(p)[0], j, mode)
    else {
      val w = p.counts.started + 1
      val more = { ...p, counts: { ...p.counts, started: w },
        workers: p.workers.put(w, { job: 0, key: 0, forgetting: false, wait: 0, turn: 0 }) }
      give(emit(more, "start", w, 0), w, j, mode)
    }
  }
  pure def pumped(p: Pool): Pool = trimmed(p.queue.foldl(p, placed))

  pure def submitted(p: Pool, j: int, task: int, key: int, finish: bool): Pool = {
    ...p, jobs: p.jobs.put(j, { task: task, key: key, first: false, finish: finish, finishing: false, worker: 0 }),
    queue: p.queue.append(j),
  }
  pure def evict(p: Pool, w: int): Pool = tidy(emit({
    ...p, holders: without(p.holders, w),
    workers: p.workers.set(w, { job: 0, key: 0, forgetting: true, wait: 0, turn: p.workers.get(w).turn + 1 }),
  }, "forget", w, 0))

  pure def replied(p: Pool, j: int, w: int, held: bool, lost: bool): Pool = {
    val finishing = p.jobs.get(j).finishing
    val key = if (held) p.workers.get(w).key else 0
    val counts = { ...p.counts,
      lost: p.counts.lost + (if (lost) 1 else 0),
      answered: p.counts.answered + (if (lost or finishing) 0 else 1),
      dropped: p.counts.dropped + (if (finishing) 1 else 0) }
    val done = { ...p, counts: counts, jobs: p.jobs.mapRemove(j),
      workers: p.workers.set(w, { ...p.workers.get(w), job: 0, key: key, wait: 0 }) }
    trimmed(if (key == 0) { ...done, idle: done.idle.append(w) }
      else if (key.in(done.revoked) and not(wanted(done, key))) evict(done, w)
      else { ...done, holders: done.holders.append(w) })
  }
  pure def letGo(p: Pool, w: int): Pool = trimmed({
    ...p, idle: p.idle.append(w), workers: p.workers.setBy(w, worker => { ...worker, forgetting: false, wait: 0 })
  })

  // One past its slice counts again when so many wait that this one is counted.
  pure def parkedJob(p: Pool, w: int): Pool = {
    val wait = if (inWait(p, 1).size() < p.cap) 1 else 2
    trimmed({ ...p, workers: p.workers.setBy(w, worker => { ...worker, wait: wait }) })
  }
  // It may have waited more than once since the pool last heard of it.
  pure def resumedJob(p: Pool, w: int, turn: int): Pool =
    trimmed({ ...p, workers: p.workers.setBy(w, worker => { ...worker, wait: 3, turn: turn }) })
  // It keeps its instance and its worker, and leaves its place. The timer thread says so,
  // which can be late: the turn that it means is over then, or the job waits.
  pure def pastJob(p: Pool, w: int, turn: int): Pool = {
    val worker = p.workers.get(w)
    if (worker.turn == turn and worker.wait.in(Set(0, 3)) and (worker.job != 0 or worker.forgetting))
      { ...p, workers: p.workers.set(w, { ...worker, wait: 4 }) }
    else p
  }
  // What a note says. One of an earlier turn counts for nothing.
  pure def heard(p: Pool, w: int, note: { at: str, turn: int }): Pool = {
    val known = p.workers.get(w).turn
    val woken = if (note.turn > known) resumedJob(p, w, note.turn) else p
    if (note.turn < known) p
    else if (note.at == "parked") parkedJob(woken, w)
    else if (note.at == "past") pastJob(woken, w, note.turn)
    else woken
  }
  // A stopped worker's coroutine ended.
  pure def leftPool(p: Pool): Pool = if (p.closed) p else { ...p, leaving: p.leaving - 1 }

  // An idle worker lets a released state go once no job waits for it.
  pure def settled(p: Pool, key: int): Pool = {
    val idle = holdersOf(p, key).filter(w => p.workers.get(w).job == 0)
    if (key.in(p.revoked) and not(wanted(p, key))) idle.fold(p, evict) else p
  }
  pure def dequeue(p: Pool, j: int): Pool =
    trimmed(settled({ ...p, jobs: p.jobs.mapRemove(j), queue: without(p.queue, j) }, p.jobs.get(j).key))
  pure def stop(p: Pool, j: int): Pool = {
    val w = p.jobs.get(j).worker
    tidy(emit({ ...p, jobs: p.jobs.mapRemove(j), workers: p.workers.mapRemove(w),
      leaving: p.leaving + 1, counts: { ...p.counts, stopped: p.counts.stopped + 1 } }, "stop", w, j))
  }
  pure def cancelled(p: Pool, j: int): Pool =
    if (isWaiting(p, j)) dequeue(p, j)
    else if (p.jobs.get(j).finish) { ...p, jobs: p.jobs.setBy(j, job => { ...job, finishing: true }) }
    else stop(p, j)
  pure def expired(p: Pool, j: int): Pool = {
    val counted = { ...p, counts: { ...p.counts, timedOut: p.counts.timedOut + 1 } }
    if (isWaiting(p, j)) dequeue(counted, j) else stop(counted, j)
  }
  // A job goes before all that do not, and those keep their order. One that waits for a
  // state gets a copy of its own, `key`, because the holder's job may never end.
  pure def goneFirst(p: Pool, j: int, key: int): Pool = {
    val job = p.jobs.get(j)
    val waits = isWaiting(p, j)
    val rest = without(p.queue, j)
    val order = rest.select(k => p.jobs.get(k).first and k < j).append(j)
      .concat(rest.select(k => p.jobs.get(k).first and k > j)).concat(rest.select(k => not(p.jobs.get(k).first)))
    val own = waits and job.key != 0
    val moved = { ...p, jobs: p.jobs.set(j, { ...job, first: true, key: if (own) key else job.key }),
      queue: if (waits) order else p.queue, revoked: if (own) p.revoked.union(Set(key)) else p.revoked }
    if (waits) trimmed(settled(moved, job.key)) else moved
  }
  // The app is certain to end, and nothing waits for this job.
  pure def quitted(p: Pool, j: int): Pool = stop(p, j)
  pure def released(p: Pool, key: int): Pool =
    trimmed(settled({ ...p, revoked: p.revoked.union(Set(key)) }, key))
  pure def tornDown(p: Pool): Pool = {
    ...fresh(p.limit, p.cap, p.slices), counts: p.counts, closed: true,
    out: p.workers.keys().map(w => { mode: "stop", worker: w, job: p.workers.get(w).job, turn: p.workers.get(w).turn }),
  }

  // A worker's thread: idle (0), with an order it has not taken (1), running
  // it (2), done with it (3), or with its answer posted (4).
  // Began is the turn of its order. It is asleep while a hosted function waits. Mail is what it posted about
  // its waits, before any answer, and gone says that its coroutine ended.
  // The board has one note for each worker, the newest. In one turn the end of the
  // slice comes after the start and before a wait, whichever is said first.
  type Mail = { at: str, turn: int }
  pure def rank(note: Mail): int = 3 * note.turn + (if (note.at == "resumed") 0 else if (note.at == "past") 1 else 2)
  pure def noted(mail: List[Mail], note: Mail): List[Mail] =
    if (mail == List() or rank(note) > rank(mail[0])) List(note) else mail
  type Thread = { phase: int, mode: str, job: int, holds: int, lost: bool, stop: bool, gone: bool,
    asleep: bool, past: bool, began: int, turn: int, mail: List[Mail] }

  var pool: Pool
  var threads: int -> Thread
  // What became of each job, for the invariants: how often the engine was
  // answered, and which jobs the page had already cancelled or timed out.
  var answers: int -> int
  var revokedJobs: Set[int]
  var wrong: Set[str]
  // A transition that can make a job placeable, with no pump since.
  var pumpDue: bool
  // The pool asks to be told of waits only while it heeds them, so a job that
  // reads a file a piece at a time does not wake the main thread for each.
  // Told says that a message is on its way, which reads the mail and pumps.
  var listens: bool
  var told: bool
  // The timer thread has seen that the turn of a worker is past its slice, and has not
  // said so yet.
  var judged: Set[{ worker: int, turn: int }]

  action openWith(limit, cap, slices) = all {
    pool' = fresh(limit, cap, slices), judged' = Set(), threads' = Map(), answers' = Map(), revokedJobs' = Set(), wrong' = Set(), pumpDue' = false,
    listens' = true, told' = false,
  }
  action open(limit, cap) = openWith(limit, cap, true)

  // The host carries the commands out before anything else happens.
  pure def carryOut(ts: int -> Thread, out: Set[Command]): int -> Thread = {
    val started = out.filter(c => c.mode == "start").fold(ts, (acc, c) => acc.put(c.worker,
      { phase: 0, mode: "", job: 0, holds: 0, lost: false, stop: false, gone: false,
        asleep: false, past: false, began: 0, turn: 0, mail: List() }))
    out.filter(c => c.mode != "start").fold(started, (acc, c) => {
      val t = acc.get(c.worker)
      acc.set(c.worker, if (c.mode == "stop") { ...t, stop: true }
        else { ...t, phase: 1, mode: c.mode, job: c.job, past: false, began: c.turn, turn: c.turn })
    })
  }
  action main(after, due) = all {
    pool' = after, pumpDue' = due, threads' = carryOut(threads, after.out),
    listens' = if (due) listens else heeds(after), told' = (due and told), judged' = judged,
  }
  val current = { ...pool, out: Set() }
  action quiet = all { answers' = answers, revokedJobs' = revokedJobs, wrong' = wrong }
  action finishJob(j) = all {
    answers' = answers, wrong' = wrong, revokedJobs' = revokedJobs.union(Set(j)),
  }

  action submit(task, j, key, finish) = all {
    not(pool.closed), not(key.in(pool.revoked)), not(j.in(answers.keys())),
    main(submitted(current, j, task, key, finish), true),
    answers' = answers.put(j, 0), revokedJobs' = revokedJobs, wrong' = wrong,
  }
  // A job of a task that has no other.
  action alone(j, key, finish) = submit(j, j, key, finish)
  // Without slices what may compute leaves a thread free when a job starts, and no more
  // than one job is above the limit.
  pure def crowds(before: Pool, after: Pool): bool = and {
    not(after.slices), after.queue.length() < before.queue.length(),
    or {
      runnable(after) > after.limit + 1,
      inWait(after, 0).union(inWait(after, 3)).union(lettingGo(after)).size() + before.leaving > 2 * after.limit + 1,
    },
  }
  // A start took a task above the limit.
  pure def exceeds(before: Pool, after: Pool): bool = before.queue.indices().exists(i => {
    val job = after.jobs.get(before.queue[i])
    job.worker != 0 and begun(after, job.task, job.first).size() > after.limit
  })
  // A job that goes first waits, and neither for a state nor for others of its task, while another one starts.
  pure def overtakes(before: Pool, after: Pool): bool =
    after.queue.select(j => after.jobs.get(j).first and holdersOf(after, after.jobs.get(j).key) == Set() and not(isFull(after, j))).length() > 0 and
      before.queue.select(j => not(before.jobs.get(j).first)).length() > after.queue.select(j => not(after.jobs.get(j).first)).length()
  // It reads all mail first, whoever asked for the pump.
  action pump = all { not(pool.closed), threads.keys().forall(w => threads.get(w).mail == List()), main(pumped(current), false),
    answers' = answers, revokedJobs' = revokedJobs, wrong' = if (crowds(current, pumped(current))) wrong.union(Set("start"))
      else if (exceeds(current, pumped(current))) wrong.union(Set("task"))
      else if (overtakes(current, pumped(current))) wrong.union(Set("order")) else wrong }
  action cancel(j) = all {
    j.in(pool.jobs.keys()), not(pool.jobs.get(j).finishing),
    main(cancelled(current, j), true), finishJob(j),
  }
  action goesFirst(j) = all {
    j.in(pool.jobs.keys()), not(pool.jobs.get(j).first),
    main(goneFirst(current, j, pool.jobs.get(j).key + 100), true), quiet,
  }
  action quits(j) = all {
    j.in(pool.jobs.keys()), not(isWaiting(pool, j)), not(pool.jobs.get(j).first),
    main(quitted(current, j), true), finishJob(j),
  }
  action timedOut(j) = all {
    j.in(pool.jobs.keys()), not(pool.jobs.get(j).finishing),
    main(expired(current, j), true),
    // The timeout is its one answer.
    answers' = answers.setBy(j, n => n + 1), wrong' = wrong, revokedJobs' = revokedJobs.union(Set(j)),
  }
  action overran(j) = all {
    j.in(pool.jobs.keys()), pool.jobs.get(j).finishing,
    main(stop(current, j), true), quiet,
  }
  action release(key) = all {
    not(key.in(pool.revoked)), wanted(pool, key) or holdersOf(pool, key).size() > 0,
    main(released(current, key), true), quiet,
  }
  action teardown = all { not(pool.closed), main(tornDown(current), false), quiet }

  // The main actor takes a posted answer. The worker may have been stopped
  // since, or its job cancelled.
  action deliver(w) = all {
    w.in(threads.keys()), threads.get(w).phase == 4, threads.get(w).mail == List(),
    {
      val t = threads.get(w)
      val inPool = w.in(pool.workers.keys())
      val after = if (not(inPool)) current
        else if (t.mode == "forget") letGo(current, w)
        else replied(current, t.job, w, t.holds != 0, t.lost)
      val sent = inPool and t.mode != "forget" and not(pool.jobs.get(t.job).finishing)
      val rested = threads.set(w, { ...t, phase: 0, mode: "", job: 0, lost: false })
      all {
        pool' = after, pumpDue' = (pumpDue or inPool), threads' = carryOut(rested, after.out),
        answers' = if (sent) answers.setBy(t.job, n => n + 1) else answers,
        wrong' = if (sent and t.job.in(revokedJobs)) wrong.union(Set("cancelled")) else wrong,
        revokedJobs' = revokedJobs, listens' = listens, told' = told, judged' = judged,
      }
    },
  }

  // It takes what a worker posted about a wait. A stopped worker's is stale.
  action deliverWait(w) = all {
    w.in(threads.keys()), threads.get(w).mail != List(),
    {
      val t = threads.get(w)
      val after = if (not(w.in(pool.workers.keys()))) current
        else heard(current, w, t.mail[0])
      all {
        pool' = after, pumpDue' = true, listens' = true, told' = told, judged' = judged, quiet,
        threads' = carryOut(threads.set(w, { ...t, mail: List() }), after.out),
      }
    },
  }
  action left(w) = all {
    w.in(threads.keys()), threads.get(w).gone, threads.get(w).phase != 4, threads.get(w).mail == List(),
    pool' = leftPool(current), pumpDue' = true, threads' = threads.mapRemove(w), listens' = listens, told' = told, judged' = judged, quiet,
  }

  // The worker's own coroutine.
  action posts(w, after) = all {
    threads' = threads.set(w, after), pool' = pool, pumpDue' = pumpDue, quiet,
    listens' = listens, told' = (told or (listens and after.mail != threads.get(w).mail)),
  }
  action worker(w, phase, after) = all { w.in(threads.keys()), threads.get(w).phase == phase, judged' = judged, posts(w, after) }
  action admit(w) = all { w.in(threads.keys()), not(threads.get(w).stop),
    worker(w, 1, { ...threads.get(w), phase: 2 }) }
  // The state that the worker has once this order's own work is done.
  def kept(t) = if (t.mode == "forget") 0
    else if (t.mode == "prepare") (if (t.job.in(pool.jobs.keys())) pool.jobs.get(t.job).key else 0)
    else t.holds
  action finished(w) = {
    val t = threads.get(w)
    all { w.in(threads.keys()), not(t.asleep), worker(w, 2, { ...t, phase: 3, holds: kept(t) }) }
  }
  action park(w) = all { w.in(threads.keys()), threads.get(w).mode != "forget", not(threads.get(w).asleep),
    not(threads.get(w).stop),
    worker(w, 2, { ...threads.get(w), asleep: true, mail: threads.get(w).mail.noted({ at: "parked", turn: threads.get(w).turn }) }) }
  // The event, the deadline or a stop ended the wait.
  action wake(w) = all { w.in(threads.keys()), threads.get(w).asleep,
    worker(w, 2, { ...threads.get(w), asleep: false, past: false, turn: threads.get(w).turn + 1,
      mail: threads.get(w).mail.noted({ at: "resumed", turn: threads.get(w).turn + 1 }) }) }
  // It let its thread go without a wait that the pool counts: a sleep of nothing, or the
  // read of a piece that came at once. The pool hears of each, so that no turn of this
  // job is taken for one of the next. Only the first tells it something, so only that
  // one sends a message.
  action yields(w) = all { w.in(threads.keys()), threads.get(w).phase == 2, threads.get(w).mode != "forget", not(threads.get(w).asleep), not(threads.get(w).stop),
    {
      val t = threads.get(w)
      val after = { ...t, past: false, turn: t.turn + 1, mail: t.mail.noted({ at: "resumed", turn: t.turn + 1 }) }
      all { threads' = threads.set(w, after), pool' = pool, pumpDue' = pumpDue, quiet, listens' = listens, judged' = judged,
        told' = (told or (listens and t.turn == t.began)) }
    } }
  // The timer thread sees it once a turn, also for a worker that lets a state go. It says
  // so later, when the job may wait, have woken or be over.
  action pass(w) = all { w.in(threads.keys()), pool.slices, threads.get(w).phase == 2, not(threads.get(w).asleep), not(threads.get(w).past),
    not(threads.get(w).stop),
    judged' = judged.union(Set({ worker: w, turn: threads.get(w).turn })), posts(w, { ...threads.get(w), past: true }) }
  action say(note) = all { note.in(judged), judged' = judged.exclude(Set(note)),
    if (note.worker.in(threads.keys())) {
      val t = threads.get(note.worker)
      posts(note.worker, { ...t, mail: t.mail.noted({ at: "past", turn: note.turn }) })
    } else all { pool' = pool, threads' = threads, pumpDue' = pumpDue, listens' = listens, told' = told, quiet } }
  // Any fault, also of a preparation, discards the instance and its state.
  action faulted(w) = all { w.in(threads.keys()), not(threads.get(w).asleep),
    worker(w, 2, { ...threads.get(w), phase: 3, holds: 0, lost: true }) }
  // The job's limit has no room for its input and the state, so it never
  // starts, and the worker keeps the state for others. That can be one it has
  // just made for this job.
  action refused(w) = {
    val t = threads.get(w)
    all { w.in(threads.keys()), t.mode != "forget", not(t.asleep),
      worker(w, 2, { ...t, phase: 3, holds: kept(t), lost: true }) }
  }
  action postAnswer(w) = all { w.in(threads.keys()), worker(w, 3, { ...threads.get(w), phase: 4 }) }
  // A stop unwinds the worker wherever it is, or the worker sees it before it
  // takes an order. What it had posted still arrives.
  action retired(w) = {
    val t = threads.get(w)
    all {
      w.in(threads.keys()), t.stop, not(t.gone), not(t.asleep),
      threads' = threads.set(w, { ...t, gone: true }),
      pool' = pool, pumpDue' = pumpDue, listens' = listens, told' = told, judged' = judged, quiet,
    }
  }

  val waiting = pool.queue.indices().map(i => pool.queue[i])
  val busy = pool.workers.keys().filter(w => pool.workers.get(w).job != 0)
  val invOneOutcome = answers.keys().forall(j => answers.get(j) <= 1)
  val invNoAnswerAfterCancel = not("cancelled".in(wrong))
  // A job past its slice holds nothing up: it counts for no place, is not at rest
  // and keeps its worker. Only woken jobs take the pool above its limit, and it shrinks as soon as
  // a worker has nothing to do.
  val invSlots = and {
    active(pool) <= pool.limit or (pool.idle == List() and
      unwanted(pool) == List()),
    inWait(pool, 1).size() <= pool.cap,
  }
  // An executor is free for jobs that wake, however long the others compute.
  val invRoomForWoken = inWait(pool, 0).size() <= pool.limit
  // A job that gave way keeps its worker, and with it the instance.
  val invPlaceKept = inWait(pool, 4).forall(w => pool.jobs.keys().contains(pool.workers.get(w).job)
    and pool.jobs.get(pool.workers.get(w).job).worker == w)
  val invStartsLeaveAThread = not("start".in(wrong))
  val invNoStartAboveTheTasksLimit = not("task".in(wrong))
  val invFirstGoFirst = not("order".in(wrong))
  val invLeavingAgrees = pool.closed or pool.leaving == threads.keys().exclude(pool.workers.keys()).size()
  // Once the pool has read what a worker posted, it knows whether it waits.
  val invWaitsAgree = pool.workers.keys().filter(w => pool.workers.get(w).job != 0 or pool.workers.get(w).forgetting).forall(w => or {
    threads.get(w).mail != List(), threads.get(w).phase == 4,
    {
      val t = threads.get(w)
      val known = pool.workers.get(w)
      and {
        t.turn == known.turn, t.asleep iff known.wait.in(Set(1, 2)),
        not(t.asleep) and t.past and not({ worker: w, turn: t.turn }.in(judged)) iff known.wait == 4,
      }
    },
  })
  val invPlacesAgree = and {
    waiting == pool.jobs.keys().filter(j => isWaiting(pool, j)),
    waiting.size() == pool.queue.length(),
    busy.map(w => pool.workers.get(w).job) == pool.jobs.keys().exclude(waiting),
    busy.forall(w => pool.jobs.get(pool.workers.get(w).job).worker == w),
  }
  // Each worker is in one place, and no two hold one state.
  val invWorkersAgree = {
    val idle = pool.idle.indices().map(i => pool.idle[i])
    val holders = pool.holders.indices().map(i => pool.holders[i])
    and {
      idle.size() == pool.idle.length(), holders.size() == pool.holders.length(),
      idle == pool.workers.keys().filter(w => pool.workers.get(w).job == 0 and pool.workers.get(w).key == 0 and not(pool.workers.get(w).forgetting)),
      holders == pool.workers.keys().filter(w => pool.workers.get(w).job == 0 and pool.workers.get(w).key != 0),
      pool.workers.keys().forall(w => pool.workers.get(w).key == 0 or holdersOf(pool, pool.workers.get(w).key) == Set(w)),
      pool.workers.keys().forall(w => pool.workers.get(w).forgetting implies pool.workers.get(w).job == 0),
    }
  }
  // What the pool believes a resting worker holds is what it holds.
  val invHeldState = pool.holders.indices().forall(i =>
    threads.get(pool.holders[i]).holds == pool.workers.get(pool.holders[i]).key)
  // Nothing keeps a state whose file the page released but a job for it.
  val invReleasedStateGoes = pool.holders.indices().forall(i => {
    val key = pool.workers.get(pool.holders[i]).key
    key.in(pool.revoked) implies wanted(pool, key)
  })
  val invStoppedWorkerLeftPool = threads.keys().forall(w =>
    threads.get(w).stop iff not(w.in(pool.workers.keys())))
  // After a pump each waiting job waits for a worker that will come free.
  val invNoStarvedQueue = pumpDue or pool.closed or waiting.forall(j => {
    val holders = holdersOf(pool, pool.jobs.get(j).key)
    not(mayStart(pool)) or isFull(pool, j) or (if (holders != Set()) holders.subseteq(busy) else false)
  })
  // Whatever runs, a job without a state to wait for waits only for the first slice of a
  // job that started before, for stopped workers, or while its own task is full. So a task whose
  // jobs never end holds up only itself. Without slices it can also wait
  // for one that is above the limit.
  val invWaitsForAFirstSlice = pumpDue or pool.closed or waiting.forall(j => or {
    holdersOf(pool, pool.jobs.get(j).key) != Set(), inWait(pool, 0) != Set(), pool.leaving >= 2 * pool.limit + 1, isFull(pool, j),
    not(pool.slices) and runnable(pool) + lettingGo(pool).size() + pool.leaving > pool.limit,
  })
  // A wait that matters is never left unread.
  val invWaitsAreHeard = pumpDue or pool.closed or told or not(heeds(pool))
    or threads.keys().forall(w => threads.get(w).mail == List() or isKnown(w))
  // What a job said without a message leaves the pool's decision as it is.
  def isKnown(w) = threads.get(w).mail[0].at == "resumed" and
    (not(w.in(pool.workers.keys())) or pool.workers.get(w).wait != 0 and pool.workers.get(w).turn >= threads.get(w).began)
  val invNothingAfterTeardown = pool.closed implies
    pool.jobs.keys() == Set() and pool.workers.keys() == Set() and pool.queue == List()
  val invCountersAgree = pool.closed or pool.counts.started == pool.workers.keys().size() + pool.counts.stopped + pool.counts.retired
  val allInvariants = and {
    invOneOutcome, invNoAnswerAfterCancel, invSlots, invRoomForWoken, invPlaceKept, invLeavingAgrees, invWaitsAgree, invPlacesAgree, invWorkersAgree, invHeldState,
    invReleasedStateGoes, invStoppedWorkerLeftPool, invNoStarvedQueue, invWaitsForAFirstSlice, invStartsLeaveAThread, invNoStartAboveTheTasksLimit, invFirstGoFirst, invWaitsAreHeard, invNothingAfterTeardown, invCountersAgree,
  }
}

// One pool of a real run. The capture has the main actor's transitions, in
// the order it made them, and a snapshot now and then. A worker's side of a
// job is in the job's own effect_records and service_requests traces.
module worker_pool_rules {
  const LIMIT: int
  // WorkerSchedule.waitingCap
  pure val WAITING = 10000
  import worker_pool_machine as machine
  var native: machine::Pool

  pure def bit(b: bool): int = if (b) 1 else 0
  pure def ordered(ids: Set[int]): List[int] =
    ids.fold(List(), (out, id) => out.select(x => x < id).append(id).concat(out.select(x => x > id)))
  pure def counted(list: List[int]): List[int] = List(list.length()).concat(list)
  pure def encode(p: machine::Pool): List[int] = {
    val c = p.counts
    val start = List(p.limit, bit(p.slices), c.started, c.answered, c.lost, c.stopped, c.timedOut, c.dropped, c.retired,
      p.leaving, p.jobs.keys().size())
    val jobs = ordered(p.jobs.keys().filter(j => p.jobs.get(j).first)).concat(ordered(p.jobs.keys().filter(j => not(p.jobs.get(j).first)))).foldl(start,
      (out, j) => { val job = p.jobs.get(j)
        out.concat(List(j, job.task, job.key, bit(job.first), bit(job.finish), bit(job.finishing), job.worker)) })
    ordered(p.workers.keys()).foldl(jobs.append(p.workers.keys().size()),
      (out, w) => { val worker = p.workers.get(w)
        out.concat(List(w, worker.job, worker.key, bit(worker.forgetting), worker.wait, worker.turn)) })
      .concat(counted(p.idle)).concat(counted(p.holders)).concat(counted(ordered(p.revoked)))
  }
  pure def decode(data: List[int]): machine::Pool = {
    val jobsEnd = 11 + data[10] * 7
    val workersEnd = jobsEnd + 1 + data[jobsEnd] * 6
    val holdersAt = workersEnd + 1 + data[workersEnd]
    val revokedAt = holdersAt + 1 + data[holdersAt]
    val jobs = 0.range(data[10]).foldl(Map(), (acc, i) => { val p = 11 + i * 7
      acc.put(data[p], { task: data[p + 1], key: data[p + 2], first: data[p + 3] == 1, finish: data[p + 4] == 1, finishing: data[p + 5] == 1, worker: data[p + 6] }) })
    { ...machine::fresh(data[0], WAITING, data[1] == 1), jobs: jobs, leaving: data[9],
      // A job is numbered as it is submitted, so this is their order.
      queue: ordered(jobs.keys().filter(j => jobs.get(j).worker == 0 and jobs.get(j).first))
        .concat(ordered(jobs.keys().filter(j => jobs.get(j).worker == 0 and not(jobs.get(j).first)))),
      workers: 0.range(data[jobsEnd]).foldl(Map(), (acc, i) => { val p = jobsEnd + 1 + i * 6
        acc.put(data[p], { job: data[p + 1], key: data[p + 2], forgetting: data[p + 3] == 1,
          wait: data[p + 4], turn: data[p + 5] }) }),
      idle: data.slice(workersEnd + 1, holdersAt), holders: data.slice(holdersAt + 1, revokedAt),
      revoked: data.slice(revokedAt + 1, data.length()).foldl(Set(), (s, key) => s.union(Set(key))),
      counts: { started: data[2], answered: data[3], lost: data[4], stopped: data[5],
        timedOut: data[6], dropped: data[7], retired: data[8] } }
  }

  action restore(data) = all { data[0] == LIMIT, native' = decode(data), machine::open(LIMIT, WAITING) }
  def matches(data) = encode(native) == data
  action become(after) = all {
    native' = { ...after, out: Set() }, machine::pool' = machine::pool, machine::threads' = machine::threads,
    machine::pumpDue' = machine::pumpDue, machine::listens' = machine::listens, machine::told' = machine::told, machine::judged' = machine::judged, machine::quiet,
  }
  def running(j) = native.jobs.keys().contains(j) and not(machine::isWaiting(native, j))
  def live(j) = native.jobs.keys().contains(j) and not(native.jobs.get(j).finishing)
  action capture_submit(args) = all {
    not(native.jobs.keys().contains(args[0])), become(machine::submitted(native, args[0], args[1], args[2], args[3] == 1)),
  }
  action capture_pump(args) = all { args == List(), not(native.closed), become(machine::pumped(native)) }
  action capture_answered(args) = all {
    running(args[0]), native.jobs.get(args[0]).worker == args[1],
    become(machine::replied(native, args[0], args[1], args[2] == 1, args[3] == 1)),
  }
  action capture_forgot(args) = all { native.workers.get(args[0]).forgetting, become(machine::letGo(native, args[0])) }
  action capture_cancel(args) = all { live(args[0]), become(machine::cancelled(native, args[0])) }
  action capture_timedOut(args) = all { live(args[0]), become(machine::expired(native, args[0])) }
  // The second number is the job's own copy of its state, if it waits for one.
  action capture_goFirst(args) = all { native.jobs.keys().contains(args[0]), not(native.jobs.get(args[0]).first),
    become(machine::goneFirst(native, args[0], args[1])) }
  action capture_quit(args) = all { running(args[0]), not(native.jobs.get(args[0]).first), become(machine::quitted(native, args[0])) }
  action capture_overran(args) = all {
    running(args[0]), native.jobs.get(args[0]).finishing, become(machine::stop(native, args[0])),
  }
  def at(w) = native.workers.get(w).wait
  action capture_parked(args) = all { native.workers.get(args[0]).job != 0, not(at(args[0]).in(Set(1, 2))),
    become(machine::parkedJob(native, args[0])) }
  action capture_resumed(args) = all { args[1] > native.workers.get(args[0]).turn,
    become(machine::resumedJob(native, args[0], args[1])) }
  // Only a note that counts is recorded.
  action capture_past(args) = all { machine::pastJob(native, args[0], args[1]) != native,
    become(machine::pastJob(native, args[0], args[1])) }
  action capture_left(args) = all { args == List(), native.leaving > 0, become(machine::leftPool(native)) }
  action capture_release(args) = become(machine::released(native, args[0]))
  action capture_teardown(args) = all { args == List(), not(native.closed), become(machine::tornDown(native)) }
  action checkpoint = all { machine::inWait(native, 1).size() <= native.cap, become(native) }
}

module worker_pool {
  import worker_pool_machine.*
  import worker_pool_rules(LIMIT = 2) as recorded

  pure val JOBS = 6
  // One job can wait uncounted, so the pool is often full of waiting jobs. A
  // pool of one worker reaches the rarer states in fewer steps.
  action init = { nondet limit = Set(1, 2).oneOf() nondet slices = Set(true, false).oneOf() openWith(limit, 1, slices) }
  action two = open(2, 1)
  // Ids are never reused, so the next one is always the next number.
  val nextJob = answers.keys().size() + 1

  // A pump with nothing new to place changes nothing, so leave those out.
  // Few jobs are stopped and few states released, or the pool would never be full.
  action step = {
    nondet rare = 1.to(12).oneOf()
    any {
      all { nextJob <= JOBS, nondet task = Set(1, 1, 2).oneOf() nondet key = Set(0, 0, 1, 2).oneOf() nondet finish = Set(true, false).oneOf()
        submit(task, nextJob, key, finish) },
      all { pumpDue, pump },
      all { pool.jobs.keys() != Set(), nondet j = pool.jobs.keys().oneOf() any {
        all { rare == 1, any { cancel(j), timedOut(j), quits(j) } }, all { rare == 2, goesFirst(j) }, overran(j) } },
      all { rare < 3, nondet key = Set(1, 2).oneOf() release(key) },
      all { judged != Set(), nondet note = judged.oneOf() say(note) },
      all { nextJob > 3, rare == 2, teardown },
      all { threads.keys() != Set(), nondet w = threads.keys().oneOf() any {
        admit(w), all { rare < 5, finished(w) }, all { rare == 1, any { faulted(w), refused(w) } }, postAnswer(w), retired(w), deliver(w),
        park(w), yields(w), pass(w), wake(w), deliverWait(w), left(w) } },
    }
  }

  action answer(w) = finished(w).then(postAnswer(w)).then(deliver(w))
  run runs(w) = admit(w).then(finished(w)).then(postAnswer(w))

  run replyRacesCancelTest = two
    .then(alone(1, 0, false)).then(pump).then(admit(1)).then(finished(1)).then(postAnswer(1))
    .then(cancel(1)).then(deliver(1))
    .expect(answers.get(1) == 0 and pool.workers.keys() == Set() and allInvariants)

  run replyRacesTimeoutTest = two
    .then(alone(1, 0, false)).then(pump).then(admit(1)).then(finished(1)).then(postAnswer(1))
    .then(timedOut(1)).then(deliver(1))
    .expect(answers.get(1) == 1 and pool.counts.answered == 0 and allInvariants)

  run cancelQueuedNeverStartsTest = two
    .then(alone(1, 0, false)).then(cancel(1)).then(pump)
    .expect(pool.counts.started == 0 and threads == Map() and allInvariants)

  run finishJobCancelledThenOverrunsTest = two
    .then(alone(1, 0, true)).then(pump).then(admit(1)).then(cancel(1))
    .expect(1.in(pool.workers.keys()))
    .then(overran(1)).then(retired(1)).then(left(1))
    .expect(pool.workers.keys() == Set() and threads == Map() and answers.get(1) == 0 and allInvariants)

  run preparedJobWaitsForBusyHolderTest = two
    .then(alone(1, 1, false)).then(alone(2, 1, false)).then(alone(3, 0, false)).then(pump)
    .expect(pool.queue == List(2) and pool.jobs.get(3).worker == 2)
    .then(runs(1)).then(deliver(1)).then(pump)
    .expect(pool.out == Set({ mode: "ask", worker: 1, job: 2, turn: 2 }) and allInvariants)

  run longestIdleHolderIsReplacedTest = two
    .then(alone(1, 1, false)).then(alone(2, 2, false)).then(pump)
    .then(runs(2)).then(deliver(2)).then(runs(1)).then(deliver(1))
    .then(alone(3, 3, false)).then(pump)
    .expect(pool.workers.get(2).key == 3 and pool.workers.get(1).key == 1 and allInvariants)

  run lostWorkerIsReplacedTest = two
    .then(alone(1, 1, false)).then(alone(2, 1, false)).then(pump)
    .then(admit(1)).then(faulted(1)).then(postAnswer(1)).then(deliver(1)).then(pump)
    .expect(pool.out == Set({ mode: "prepare", worker: 1, job: 2, turn: 2 }) and pool.counts.lost == 1 and allInvariants)

  run refusedJobLeavesStateTest = two
    .then(alone(1, 1, false)).then(alone(2, 1, false)).then(alone(3, 1, false)).then(pump)
    .then(runs(1)).then(deliver(1)).then(pump)
    .then(admit(1)).then(refused(1)).then(postAnswer(1)).then(deliver(1)).then(pump)
    .expect(pool.out == Set({ mode: "ask", worker: 1, job: 3, turn: 3 }) and pool.counts.lost == 1 and allInvariants)

  run refusedJobLeavesItsNewStateTest = two
    .then(alone(1, 1, false)).then(alone(2, 1, false)).then(pump)
    .then(admit(1)).then(refused(1)).then(postAnswer(1)).then(deliver(1)).then(pump)
    .expect(pool.out == Set({ mode: "ask", worker: 1, job: 2, turn: 2 }) and pool.counts.lost == 1 and allInvariants)

  run stopBeforeStartThenReuseTest = two
    .then(alone(1, 0, false)).then(alone(2, 0, false)).then(alone(3, 0, false)).then(pump)
    .then(cancel(1)).then(retired(1)).then(pump)
    .expect(pool.jobs.get(3).worker == 3 and pool.workers.keys() == Set(2, 3) and allInvariants)

  run releasedFileLetsStateGoTest = two
    .then(alone(1, 1, false)).then(alone(2, 1, false)).then(pump).then(release(1))
    .then(runs(1)).then(deliver(1)).then(pump).expect(pool.jobs.get(2).worker == 1)
    .then(runs(1)).then(deliver(1))
    .expect(pool.workers.get(1).forgetting and pool.revoked == Set() and allInvariants)
    .then(alone(3, 0, false)).then(alone(4, 0, false)).then(pump)
    .expect(pool.jobs.get(3).worker == 2 and pool.jobs.get(4).worker == 3 and allInvariants)
    .then(runs(1)).then(deliver(1)).expect(pool.workers.keys() == Set(2, 3) and allInvariants)

  run releasedStateGoesWithItsLastJobTest = two
    .then(alone(1, 1, false)).then(pump).then(runs(1)).then(deliver(1))
    .then(alone(2, 1, false)).then(release(1)).expect(pool.holders == List(1))
    .then(cancel(2))
    .expect(pool.workers.get(1).forgetting and pool.revoked == Set() and allInvariants)

  action naps(w) = admit(w).then(park(w)).then(deliverWait(w))
  action wakes(w) = wake(w).then(deliverWait(w))

  run queuedJobHearsOfAWaitTest = open(1, 1)
    .then(alone(1, 0, false)).then(alone(2, 0, false)).then(pump).then(admit(1)).then(park(1))
    .expect(told and allInvariants)

  // Nobody was queued when the first job began to wait, so nobody was told.
  run laterJobFindsAnUnheardWaitTest = open(1, 1)
    .then(alone(1, 0, false)).then(pump).then(admit(1)).then(park(1)).expect(not(told) and allInvariants)
    .then(alone(2, 0, false)).then(deliverWait(1)).then(pump)
    .expect(pool.jobs.get(2).worker == 2 and allInvariants)

  run queuedJobStartsWhileOtherSleepsTest = open(1, 1)
    .then(alone(1, 0, false)).then(alone(2, 0, false)).then(pump).expect(pool.queue == List(2))
    .then(naps(1)).then(pump).expect(pool.jobs.get(2).worker == 2 and allInvariants)
    .then(wakes(1)).expect(active(pool) == 2)
    .then(finished(1)).then(postAnswer(1)).then(deliver(1))
    .expect(pool.workers.keys() == Set(2) and pool.counts.retired == 1 and allInvariants)
    .then(retired(1)).then(left(1)).expect(pool.leaving == 0 and allInvariants)

  run idleWorkerLeavesForWokenJobTest = open(1, 1)
    .then(alone(1, 0, false)).then(pump).then(naps(1)).then(alone(2, 0, false)).then(pump)
    .then(runs(2)).then(deliver(2)).expect(pool.idle == List(2) and active(pool) == 1)
    .then(wakes(1)).expect(pool.workers.keys() == Set(1) and pool.counts.retired == 1 and allInvariants)

  run parkedJobStoppedTest = open(1, 1)
    .then(alone(1, 0, false)).then(pump).then(naps(1)).then(cancel(1))
    .expect(pool.workers == Map() and pool.leaving == 1)
    .then(wake(1)).then(retired(1)).then(deliverWait(1)).then(left(1))
    .expect(threads == Map() and pool.leaving == 0 and answers.get(1) == 0 and allInvariants)

  run capFullKeepsCountingTest = two
    .then(alone(1, 0, false)).then(alone(2, 0, false)).then(alone(3, 0, false)).then(alone(4, 0, false))
    .then(pump).then(naps(1)).then(naps(2)).then(pump)
    .expect(pool.jobs.get(3).worker == 3 and pool.queue == List(4) and allInvariants)

  action said(w) = say({ worker: w, turn: threads.get(w).turn })
  action turns(w) = pass(w).then(said(w)).then(deliverWait(w))

  // One job more starts for each that is past its slice, and only then.
  run longJobsHoldNothingUpTest = two
    .then(alone(1, 0, false)).then(alone(2, 0, false)).then(alone(3, 0, false)).then(alone(4, 0, false))
    .then(pump).then(admit(1)).then(admit(2)).then(turns(1)).then(pump).expect(pool.queue == List(3, 4) and allInvariants)
    .then(turns(2)).then(pump).expect(pool.jobs.get(3).worker == 3 and pool.queue == List(4) and allInvariants)
    .then(runs(3)).then(deliver(3)).expect(pool.idle == List(3) and allInvariants)
    .then(pump).expect(pool.jobs.get(4).worker == 3 and pool.counts.started == 3 and allInvariants)

  // Three jobs of one task in a pool for one. The first is past its slice, and only the
  // job of the other task starts. The next of its own starts once the first has ended.
  run fullTaskHoldsUpOnlyItselfTest = open(1, 1)
    .then(submit(1, 1, 0, false)).then(submit(1, 2, 0, false)).then(submit(1, 3, 0, false)).then(submit(2, 4, 0, false))
    .then(pump).then(admit(1)).then(turns(1)).then(pump).expect(pool.queue == List(2, 3) and pool.jobs.get(4).worker == 2 and allInvariants)
    .then(runs(2)).then(deliver(2)).then(pump).expect(pool.queue == List(2, 3) and allInvariants)
    .then(answer(1)).then(pump).expect(pool.queue == List(3) and allInvariants)

  // Jobs that waited wake together and take their task above the limit. The next one of the
  // task starts when enough of them have ended.
  run wokenJobsFillTheirTaskTest = open(1, 3)
    .then(submit(1, 1, 0, false)).then(pump).then(naps(1)).then(submit(1, 2, 0, false)).then(pump).then(naps(2))
    .then(wakes(1)).then(wakes(2)).then(submit(1, 3, 0, false)).then(pump)
    .expect(begun(pool, 1, false).size() == 2 and pool.queue == List(3) and allInvariants)
    .then(answer(1)).then(pump).expect(pool.queue == List(3) and allInvariants)
    .then(answer(2)).then(pump).expect(pool.queue == List() and allInvariants)

  // Whatever ends a job takes it off the count once: its cancel while it waits in the queue
  // or in the host, and a fault.
  run eachEndIsCountedOnceTest = open(1, 3)
    .then(submit(1, 1, 0, false)).then(pump).then(naps(1)).expect(begun(pool, 1, false) == Set())
    .then(submit(1, 2, 0, false)).then(submit(1, 3, 0, false)).then(submit(1, 4, 0, false)).then(pump)
    .then(cancel(1)).then(cancel(3)).then(pump).expect(begun(pool, 1, false) == Set(2) and pool.queue == List(4) and allInvariants)
    .then(admit(2)).then(faulted(2)).then(postAnswer(2)).then(deliver(2)).expect(begun(pool, 1, false) == Set() and allInvariants)
    .then(pump).expect(begun(pool, 1, false) == Set(4) and pool.queue == List() and allInvariants)

  // A quit waits for two jobs whose task is full of others. The first starts beside
  // those, and the second once the first has ended.
  run firstJobsPassTheirFullTaskTest = open(1, 1)
    .then(submit(1, 1, 0, false)).then(submit(1, 2, 0, true)).then(submit(1, 3, 0, true)).then(pump).then(admit(1)).then(turns(1))
    .then(goesFirst(2)).then(goesFirst(3)).then(pump).expect(pool.jobs.get(2).worker == 2 and pool.queue == List(3) and allInvariants)
    .then(admit(2)).then(turns(2)).then(pump).expect(pool.queue == List(3) and allInvariants)
    .then(finished(2)).then(postAnswer(2)).then(deliver(2)).then(pump).expect(pool.jobs.get(3).worker == 2 and allInvariants)

  run shortJobsStartNothingExtraTest = two
    .then(alone(1, 0, false)).then(alone(2, 0, false)).then(alone(3, 0, false)).then(alone(4, 0, false))
    .then(pump).then(runs(1)).then(deliver(1)).then(pump).then(runs(2)).then(deliver(2)).then(pump)
    .expect(pool.queue == List() and pool.counts.started == 2 and allInvariants)

  // Two jobs wake again and again. Neither keeps the third from its start.
  run wokenJobsHoldNothingUpTest = open(1, 3)
    .then(alone(1, 0, false)).then(pump).then(naps(1)).then(alone(2, 0, false)).then(pump).then(naps(2))
    .then(wakes(1)).then(wakes(2)).then(alone(3, 0, false)).then(alone(4, 0, false)).then(pump)
    .expect(pool.jobs.get(3).worker == 3 and pool.queue == List(4) and allInvariants)

  // The timer's note comes after the job began to wait, and after it woke.
  run lateNoteOfAWaitingJobTest = open(1, 1)
    .then(alone(1, 0, false)).then(alone(2, 0, false)).then(pump).then(admit(1)).then(pass(1)).then(park(1)).then(deliverWait(1))
    .then(say({ worker: 1, turn: 1 })).then(deliverWait(1)).expect(pool.workers.get(1).wait == 1 and allInvariants)

  run lateNoteOfAWokenJobTest = open(1, 1)
    .then(alone(1, 0, false)).then(alone(2, 0, false)).then(pump).then(admit(1)).then(pass(1)).then(park(1)).then(wake(1))
    .then(say({ worker: 1, turn: 1 })).then(deliverWait(1))
    .expect(pool.workers.get(1).wait == 3 and allInvariants)

  // It waits twice before the pool looks, and is then past its slice.
  run pastAfterTwoUnheardWaitsTest = open(1, 1)
    .then(alone(1, 0, false)).then(alone(2, 0, false)).then(pump).then(admit(1)).then(park(1)).then(wake(1)).then(park(1)).then(wake(1))
    .then(deliverWait(1)).expect(pool.workers.get(1).turn == 3 and allInvariants)
    .then(turns(1)).expect(pool.workers.get(1).wait == 4 and allInvariants)

  // The state that has been idle the longest is wanted. The other one goes.
  run unwantedStateGoesFirstTest = two
    .then(alone(1, 1, false)).then(alone(2, 2, false)).then(pump).then(runs(1)).then(deliver(1)).then(runs(2)).then(deliver(2))
    .then(alone(3, 0, false)).then(alone(4, 1, false)).then(pump)
    .expect(pool.jobs.get(3).worker == 2 and pool.jobs.get(4).worker == 1 and pool.counts.started == 2 and allInvariants)

  run lateNoteOfAnEarlierJobTest = open(1, 1)
    .then(alone(1, 0, false)).then(alone(2, 0, false)).then(pump).then(admit(1)).then(pass(1)).then(finished(1)).then(postAnswer(1))
    .then(deliver(1)).then(pump).then(say({ worker: 1, turn: 1 })).then(deliverWait(1))
    .expect(pool.jobs.get(2).worker == 1 and pool.workers.get(1).wait == 0 and allInvariants)

  // A job past its slice waits in a pool that has no room for one more waiting job.
  run countedAgainWhenItWaitsTest = open(1, 1)
    .then(alone(1, 0, false)).then(pump).then(admit(1)).then(turns(1)).then(alone(2, 0, false)).then(pump).then(naps(2))
    .then(alone(3, 0, false)).then(pump).then(runs(3)).then(deliver(3)).expect(pool.idle == List(3) and active(pool) == 1)
    .then(alone(4, 0, false)).then(park(1)).then(deliverWait(1))
    .expect(pool.workers.get(1).wait == 2 and pool.idle == List() and pool.counts.retired == 1 and allInvariants)

  // A quit waits for the last of four jobs. It starts before those asked for earlier.
  run goesBeforeEarlierJobsTest = open(1, 1)
    .then(alone(1, 0, false)).then(alone(2, 0, false)).then(alone(3, 0, false)).then(alone(4, 0, true)).then(pump)
    .then(goesFirst(4)).then(pump).expect(pool.queue == List(4, 2, 3) and allInvariants)
    .then(admit(1)).then(turns(1)).then(pump).expect(pool.jobs.get(4).worker == 2 and pool.queue == List(2, 3) and allInvariants)
    .then(quits(1)).expect(pool.counts.stopped == 1 and pool.jobs.keys() == Set(2, 3, 4) and allInvariants)

  // The worker with its state computes for good, so a job that goes first prepares its own.
  run goesFirstWithItsOwnStateTest = open(1, 1)
    .then(alone(1, 1, false)).then(pump).then(admit(1)).then(alone(2, 1, true)).then(turns(1)).then(pump)
    .expect(pool.queue == List(2)).then(goesFirst(2)).then(pump)
    .expect(pool.jobs.get(2).worker == 2 and pool.workers.get(2).key == 101 and allInvariants)
    .then(runs(2)).then(deliver(2)).expect(pool.workers.get(2).forgetting and allInvariants)

  // A job let its thread go twice without a wait that counts. The timer then says that
  // its slice is over, which arrives when the worker has the next job. That job's own
  // wait is still heard.
  run lateNoteAfterYieldsTest = open(1, 1)
    .then(alone(1, 0, false)).then(alone(2, 0, false)).then(pump).then(admit(1)).then(yields(1)).then(yields(1)).then(pass(1))
    .then(finished(1)).then(postAnswer(1)).then(deliverWait(1)).then(deliver(1)).then(pump)
    .expect(pool.jobs.get(2).worker == 1 and pool.workers.get(1).turn == 4)
    .then(say({ worker: 1, turn: 3 })).then(deliverWait(1)).expect(pool.workers.get(1).wait == 0)
    .then(admit(1)).then(park(1)).then(deliverWait(1)).expect(pool.workers.get(1).wait == 1 and allInvariants)

  // One that only yields is known to be past its start, so the next job starts.
  run yieldingJobHoldsNothingUpTest = open(1, 1)
    .then(alone(1, 0, false)).then(alone(2, 0, false)).then(pump).then(admit(1)).then(yields(1)).expect(told).then(deliverWait(1)).then(pump)
    .expect(pool.jobs.get(2).worker == 2 and allInvariants).then(yields(1)).expect(threads.get(1).mail != List() and allInvariants)

  // A state that takes long to let go leaves its place, also behind an endless job.
  run longForgetLeavesItsPlaceTest = open(1, 1)
    .then(alone(1, 1, false)).then(pump).then(release(1)).then(runs(1)).then(deliver(1))
    .expect(pool.workers.get(1).forgetting).then(admit(1)).then(turns(1))
    .expect(active(pool) == 0 and allInvariants)
    .then(alone(2, 0, false)).then(pump).then(runs(2)).then(deliver(2)).then(alone(3, 0, false)).then(pump)
    .expect(pool.jobs.get(3).worker == 2 and pool.counts.started == 2 and allInvariants)

  // A later job whose state is held does not pass an earlier one, and keeps its state.
  run heldStateIsNoShortcutTest = open(1, 1)
    .then(alone(1, 1, false)).then(pump).then(runs(1)).then(deliver(1))
    .then(alone(2, 0, false)).then(alone(3, 1, false)).then(pump)
    .expect(pool.jobs.get(2).worker == 2 and pool.queue == List(3) and pool.workers.get(1).key == 1 and allInvariants)
    .then(runs(2)).then(deliver(2)).then(pump)
    .expect({ mode: "ask", worker: 1, job: 3, turn: 2 }.in(pool.out) and allInvariants)

  // Without slices one job starts above the limit, and the next waits until one waits or ends.
  run oneStartsAboveTheLimitTest = openWith(1, 3, false)
    .then(alone(1, 0, false)).then(pump).then(naps(1)).then(wakes(1)).then(alone(2, 0, false)).then(pump)
    .expect(pool.jobs.get(2).worker == 2).then(naps(2)).then(wakes(2)).then(alone(3, 0, false)).then(pump)
    .expect(pool.queue == List(3) and allInvariants)
    .then(finished(1)).then(postAnswer(1)).then(deliver(1)).then(pump)
    .expect(pool.queue == List() and allInvariants)

  run cancelledPastItsSliceTest = open(1, 1)
    .then(alone(1, 0, false)).then(pump).then(admit(1)).then(turns(1)).then(cancel(1))
    .expect(pool.workers == Map() and pool.leaving == 1 and allInvariants)

  run computingJobsLeaveRoomForWokenTest = open(1, 9)
    .then(alone(1, 0, false)).then(pump).then(cancel(1))
    .then(alone(2, 0, false)).then(pump).then(cancel(2))
    .then(alone(3, 0, false)).then(pump).then(cancel(3)).then(alone(4, 0, false)).then(pump)
    .expect(pool.leaving == 3 and pool.queue == List(4) and allInvariants)
    .then(retired(1)).then(left(1)).then(pump).expect(pool.jobs.get(4).worker == 4 and allInvariants)

  run captureTest = recorded::restore(List(2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    .then(recorded::capture_submit(List(7, 0, 1, 0))).then(recorded::capture_submit(List(9, 1, 1, 1)))
    .then(recorded::capture_pump(List())).then(recorded::capture_release(List(1)))
    .expect(recorded::matches(List(2, 1, 1, 0, 0, 0, 0, 0, 0, 0, 2, 7, 0, 1, 0, 0, 0, 1, 9, 1, 1, 0, 1, 0, 0,
      1, 1, 7, 1, 0, 0, 1, 0, 0, 1, 1)))
    .then(recorded::capture_past(List(1, 1))).then(recorded::capture_parked(List(1))).then(recorded::capture_resumed(List(1, 2)))
    .expect(recorded::native.workers.get(1).wait == 3 and recorded::native.workers.get(1).turn == 2)
    .then(recorded::capture_answered(List(7, 1, 1, 0))).then(recorded::capture_pump(List()))
    .then(recorded::capture_cancel(List(9))).then(recorded::capture_answered(List(9, 1, 1, 0)))
    .then(recorded::checkpoint)
    .expect(recorded::matches(List(2, 1, 1, 1, 0, 0, 0, 1, 0, 0, 0, 1, 1, 0, 0, 1, 0, 4, 0, 0, 0)))

  run snapshotRoundTripTest = {
    val data = List(2, 0, 8, 9, 1, 3, 2, 4, 3, 1, 3, 6, 5, 2, 1, 1, 0, 0, 4, 5, 0, 0, 0, 0, 4, 8, 6, 2, 0, 0, 0, 0,
      2, 4, 4, 0, 0, 1, 2, 5, 0, 1, 0, 0, 7, 0, 1, 5, 1, 2)
    recorded::restore(data).expect(recorded::matches(data))
  }
}
