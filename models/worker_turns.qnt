// Which jobs have a thread (host/zig/src/turns.zig), and when the pool starts one.
// A job takes its place in line when the page asks for it, and again whenever it
// wakes. The line gives first slices in this order. A job that is not done after its
// slice has a thread only while it is among the LIMIT oldest of its kind. The switch
// itself, and a late signal, are the tests' of preempt.zig.
//
// The pool runs on the main thread. What it knows of the jobs are the notes that it
// has read, so it can be behind. Its rules for prepared states are in worker_pool.qnt.
// All other actions are one step under the timer's lock.
//
// With slices LIMIT threads are for the jobs past their slice, and one more is for first
// slices. A job in a long call of the host cannot give way, so it is lent one of LIMIT
// others, as is a job that was stopped and has not ended. The last thread is never lent.
//
// Where no job gives way (SLICES is false) a job keeps its thread until it waits or ends.
// The last thread is given to nobody there either.
module worker_turns_machine {
  const LIMIT: int
  const SLICES: bool
  pure val JOBS = 1.to(6)
  // How much lower the tickets of a job are that goes before all others.
  pure val AHEAD = 1000
  pure val THREADS = if (SLICES) LIMIT + 1 else 2 * LIMIT + 1
  // "asked" waits in the pool. "first" and "past" have a thread, "queued" and "aside"
  // wait for one. "asleep" waits in a hosted function, and "leaving" was stopped on
  // its thread. The age is its first ticket. A new run begins whenever it wakes.
  type Job = { at: str, age: int, ticket: int, turn: int, lent: bool, asked: bool }
  // What the pool knows: "fresh" until its slice is over, "woken", "past" or "asleep"
  // for a job, "forget" for a state that is let go, and "leaving" for one that was stopped.
  type Seen = { at: str, turn: int }
  type Note = { job: int, turn: int, at: str }

  var jobs: int -> Job
  var arrival: int
  var seen: int -> Seen
  var notes: Set[Note]
  // The page asked for something that the pool has not placed yet.
  var pumpDue: bool
  // A first slice was given while one of the oldest had no thread and there was room.
  var passedOver: bool
  // When each job was asked for or last woke, and whether a first slice was given to
  // one that came later than another in the line.
  var came: int -> int
  var outOfOrder: bool

  pure def at(js: int -> Job, place: str): Set[int] = js.keys().filter(j => js.get(j).at == place)
  pure def held(js: int -> Job, place: str): Set[int] = at(js, place).filter(j => not(js.get(j).lent))
  pure def onThreads(js: int -> Job): Set[int] = held(js, "first").union(held(js, "past")).union(held(js, "leaving"))
  pure def lent(js: int -> Job): Set[int] = js.keys().filter(j => js.get(j).lent)
  pure def soonest(js: int -> Job, ids: Set[int]): int =
    ids.filter(j => ids.forall(k => js.get(j).ticket <= js.get(k).ticket)).getOnlyElement()
  pure def eldest(js: int -> Job, ids: Set[int]): int =
    ids.filter(j => ids.forall(k => js.get(j).age <= js.get(k).age)).getOnlyElement()
  // Those of the jobs past their slice that should have a thread.
  pure def oldest(js: int -> Job): Set[int] = {
    val those = held(js, "past").union(at(js, "aside"))
    those.filter(j => those.filter(k => js.get(k).age < js.get(j).age).size() < LIMIT)
  }

  // Give the free threads out, and ask those to give way that should not have one.
  pure def dealt(js: int -> Job): int -> Job = {
    val given = 1.to(THREADS).fold(js, (acc, _) => {
      val queue = at(acc, "queued")
      val back = at(acc, "aside").intersect(oldest(acc))
      val room = held(acc, "past").size() < LIMIT and back != Set()
      if (onThreads(acc).size() >= THREADS) acc
      else if (room) acc.setBy(eldest(acc, back), j => { ...j, at: "past" })
      else if (queue != Set()) acc.setBy(soonest(acc, queue), j => { ...j, at: "first" })
      else acc
    })
    given.keys().mapBy(j => { ...given.get(j), asked: given.get(j).at == "past" and not(given.get(j).lent) and not(j.in(oldest(given))) })
  }

  pure def skips(before: int -> Job, after: int -> Job): bool =
    at(before, "queued") != at(after, "queued") and at(after, "aside") != Set() and held(after, "past").size() < LIMIT
  pure def disorders(before: int -> Job, after: int -> Job, times: int -> int): bool =
    at(before, "queued").exclude(at(after, "queued")).exists(j =>
      at(after, "queued").exists(k => times.get(k) < times.get(j)))

  action become(js) = becomes(js, came)
  action becomes(js, times) = {
    val after = dealt(js)
    all { came' = times, jobs' = after, passedOver' = (passedOver or skips(js, after)), outOfOrder' = (outOfOrder or disorders(js, after, times)) }
  }
  // The pool hears of it in some later turn of the main thread.
  action posts(note) = all { notes' = notes.union(Set(note)), seen' = seen, pumpDue' = pumpDue }
  action silent = all { notes' = notes, seen' = seen, pumpDue' = pumpDue }

  pure def rank(at: str): int = if (at == "woken") 0 else if (at == "past") 1 else if (at == "asleep") 2 else 3
  // A note counts only if it is newer than what the pool knows.
  pure def heard(s: int -> Seen, note: Note): int -> Seen =
    if (not(note.job.in(s.keys()))) s
    else if (note.at == "over") s.keys().exclude(Set(note.job)).mapBy(j => s.get(j))
    else {
      val known = s.get(note.job)
      if (known.at.in(Set("leaving", "forget"))) s
      else if (note.turn > known.turn or note.turn == known.turn and rank(note.at) > (if (known.at == "fresh") 0 else rank(known.at)))
        s.set(note.job, { at: note.at, turn: note.turn })
      else s
    }
  pure def saw(s: int -> Seen, places: Set[str]): Set[int] = s.keys().filter(j => s.get(j).at.in(places))
  pure def runnable(s: int -> Seen): int = saw(s, Set("fresh", "woken", "past")).size()
  // One more than the limit starts only when no job is in its first slice since its
  // start. Without slices no more than one job starts above the limit.
  pure def mayStart(s: int -> Seen): bool = and {
    if (SLICES) saw(s, Set("fresh", "leaving")).size() < 2 * LIMIT + 1
      else saw(s, Set("fresh", "woken", "forget", "leaving")).size() < 2 * LIMIT + 1,
    runnable(s) < LIMIT or saw(s, Set("fresh")) == Set() and (SLICES or runnable(s) < LIMIT + 1),
  }
  pure def placed(js: int -> Job, s: int -> Seen): (int -> Job, int -> Seen) =
    JOBS.fold((js, s), (acc, _) => {
      val waiting = at(acc._1, "asked")
      if (waiting == Set() or not(mayStart(acc._2))) acc
      else {
        val j = soonest(acc._1, waiting)
        (acc._1.setBy(j, job => { ...job, at: "queued" }), acc._2.put(j, { at: "fresh", turn: 0 }))
      }
    })

  action init = all {
    jobs' = Map(), arrival' = 1, seen' = Map(), notes' = Set(), pumpDue' = false, passedOver' = false, outOfOrder' = false, came' = Map(),
  }
  pure def newJob(place: str, ticket: int): Job =
    { at: place, age: ticket, ticket: ticket, turn: 0, lent: false, asked: false }
  // It takes its place in line here, and keeps it while it waits in the pool.
  action ask(j) = all {
    not(j.in(jobs.keys())), becomes(jobs.put(j, newJob("asked", arrival)), came.put(j, arrival)), arrival' = arrival + 1,
    notes' = notes, seen' = seen, pumpDue' = true,
  }
  // A worker lets a prepared state go. It is in the line as a job is.
  action evict(j) = all {
    not(j.in(jobs.keys())), becomes(jobs.put(j, newJob("queued", arrival)), came.put(j, arrival)), arrival' = arrival + 1,
    notes' = notes, seen' = seen.put(j, { at: "forget", turn: 0 }), pumpDue' = pumpDue,
  }
  // A turn of the main thread. It reads every note and starts what may start.
  val due = pumpDue or notes != Set()
  action pump = {
    val after = placed(jobs, notes.fold(seen, heard))
    all { due, become(after._1), seen' = after._2, notes' = Set(), pumpDue' = false, arrival' = arrival }
  }

  val forgets = saw(seen, Set("forget"))
  action sleeps(j) = all {
    j.in(jobs.keys()), jobs.get(j).at.in(Set("first", "past")), not(j.in(forgets)), arrival' = arrival,
    become(jobs.setBy(j, job => { ...job, at: "asleep", lent: false })), posts({ job: j, turn: jobs.get(j).turn, at: "asleep" }),
  }
  // Whoever ends the wait puts it in line. The pool hears of it before it has a thread.
  action wakes(j) = all {
    j.in(jobs.keys()), jobs.get(j).at == "asleep", arrival' = arrival + 1,
    val ticket = if (jobs.get(j).age > 0) arrival else arrival - AHEAD
    becomes(jobs.setBy(j, job => { ...job, at: "queued", ticket: ticket, turn: job.turn + 1 }), came.set(j, ticket)),
    posts({ job: j, turn: jobs.get(j).turn + 1, at: "woken" }),
  }
  action passes(j) = all {
    SLICES, j.in(jobs.keys()), jobs.get(j).at == "first", arrival' = arrival,
    become(jobs.setBy(j, job => { ...job, at: "past" })), posts({ job: j, turn: jobs.get(j).turn, at: "past" }),
  }
  action givesWay(j) = all {
    j.in(jobs.keys()), jobs.get(j).at == "past", jobs.get(j).asked or jobs.get(j).lent, arrival' = arrival,
    become(jobs.setBy(j, job => { ...job, at: "aside", lent: false })), silent,
  }
  // A quit waits for it. It goes before the others in the line, in the pool and past
  // its slice, and stays there when it wakes.
  action goesFirst(j) = all {
    j.in(jobs.keys()), jobs.get(j).at != "over", jobs.get(j).age > 0, not(j.in(forgets)), arrival' = arrival,
    becomes(jobs.setBy(j, job => { ...job, age: job.age - AHEAD, ticket: job.ticket - AHEAD }), came.setBy(j, time => time - AHEAD)), silent,
  }
  // It was asked for a whole slice, and never was in Roc's code.
  action stuck(j) = all {
    j.in(jobs.keys()), jobs.get(j).asked, lent(jobs).size() < LIMIT, arrival' = arrival,
    become(jobs.setBy(j, job => { ...job, lent: true })), silent,
  }
  action ends(j) = all {
    j.in(jobs.keys()), jobs.get(j).at.in(Set("first", "past", "leaving")), arrival' = arrival,
    become(jobs.setBy(j, job => { ...job, at: "over", lent: false })), posts({ job: j, turn: jobs.get(j).turn, at: "over" }),
  }
  // The main thread stops it. One without a thread unwinds at once, on the thread that
  // nobody is given. One with a thread is interrupted, and has a lent one until then
  // if there is one.
  action stop(j) = all {
    j.in(jobs.keys()), not(jobs.get(j).at.in(Set("over", "leaving"))), not(j.in(forgets)), arrival' = arrival,
    if (jobs.get(j).at.in(Set("asked", "queued", "aside", "asleep"))) all {
      become(jobs.setBy(j, job => { ...job, at: "over" })),
      notes' = if (jobs.get(j).at == "asked") notes else notes.union(Set({ job: j, turn: jobs.get(j).turn, at: "over" })),
    } else all {
      become(jobs.setBy(j, job => { ...job, at: "leaving", lent: job.lent or (SLICES and lent(jobs).size() < LIMIT), asked: false })),
      notes' = notes,
    },
    seen' = if (j.in(seen.keys())) seen.set(j, { at: "leaving", turn: 0 }) else seen,
    pumpDue' = true,
  }

  action step = {
    nondet j = oneOf(JOBS)
    // Few end, or the queues would stay short.
    nondet rare = oneOf(1.to(8))
    any {
      ask(j), pump, sleeps(j), wakes(j), passes(j), givesWay(j), stuck(j), all { rare < 3, evict(j) },
      all { rare == 1 or jobs.keys().contains(j) and jobs.get(j).at == "leaving", ends(j) }, all { rare == 1, stop(j) }, all { rare == 1, goesFirst(j) },
    }
  }

  val waiting = at(jobs, "asked")
  val queue = at(jobs, "queued")
  val aside = at(jobs, "aside")
  val asked = jobs.keys().filter(j => jobs.get(j).asked)
  val spent = held(jobs, "past").union(aside)

  // One thread is given to nobody, so a stopped job can always unwind.
  val invThreads = onThreads(jobs).size() <= THREADS and lent(jobs).size() <= LIMIT
    and onThreads(jobs).size() + lent(jobs).size() <= 2 * LIMIT + 1
  // While a job is in line no thread is idle. With slices one gives first slices, or is
  // about to: a job was asked to give way, or was stopped.
  val invFirstSlices = queue != Set() implies and {
    onThreads(jobs).size() == THREADS,
    not(SLICES) or held(jobs, "first") != Set() or asked != Set() or held(jobs, "leaving") != Set(),
  }
  // Nobody passes a job in line, whatever wakes or is asked for later.
  val invInOrder = not(outOfOrder)
  // A job waits in the pool only for one that was asked for before it and has not had
  // its first slice, for the main thread, or for stopped ones. Without slices it can
  // also wait for one above the limit to wait or end.
  val before = queue.union(at(jobs, "first")).filter(j => jobs.get(j).turn == 0 and not(j.in(forgets)))
  val invPoolWaitsForEarlier = due or waiting.forall(j => or {
    before.exists(k => jobs.get(k).age < jobs.get(j).age),
    // One that goes first waits at most for the first slices of those that started.
    jobs.get(j).age <= 0 and before != Set(),
    saw(seen, Set("fresh", "leaving")).size() >= 2 * LIMIT + 1,
    not(SLICES) and saw(seen, Set("fresh", "woken", "forget", "leaving")).size() > LIMIT,
  })
  // Short jobs start nothing extra.
  val invFewStart = saw(seen, Set("fresh")).size() <= LIMIT
  // Once it has read its notes, the pool is right about each job.
  val invSeenAgrees = notes != Set() or seen.keys().forall(j => {
    val job = jobs.get(j)
    seen.get(j).at.in(Set("forget", "leaving")) or seen.get(j).at ==
      (if (job.at == "asleep") "asleep" else if (job.at.in(Set("past", "aside"))) "past" else if (job.turn == 0) "fresh" else "woken")
  })
  // Past their slice, the oldest have the threads. Only one that was just asked to
  // give way, or was stopped, still has another's. One that comes back from a long
  // call of the host can find two first slices in its place. It waits for
  // one, and no other first slice comes before it.
  val invOldestRun = not(passedOver) and (asked != Set() or held(jobs, "leaving") != Set()
    or aside.intersect(oldest(jobs)) == Set() or held(jobs, "first").size() > 1)
  // The oldest of them is never asked, and nobody is while there is room for all.
  val invOldestIsLeft = asked.forall(j => spent.filter(k => jobs.get(k).age < jobs.get(j).age).size() >= LIMIT)
  val invAloneIsLeft = spent.size() <= LIMIT implies asked == Set()
  val allInvariants = and {
    invThreads, invFirstSlices, invInOrder, invPoolWaitsForEarlier, invFewStart, invSeenAgrees, invOldestRun, invOldestIsLeft, invAloneIsLeft,
  }
}

// The line and the threads as the host records them, one step at a time. A step that
// follows from the rule has to be what the rule asks for (models/captures/worker_turns.qnt).
module worker_turns_rules {
  const LIMIT: int
  const SLICES: int
  import worker_turns_machine(LIMIT = LIMIT, SLICES = (SLICES == 1)) as machine

  var line: int -> machine::Job
  // Places in line start here, and those of jobs that go before all others at 0
  // (`first_place` in timers.zig).
  pure val FIRST = 1099511627776
  pure val PLACES = List("queued", "first", "past", "aside", "leaving")

  action become(js) = all {
    line' = js, machine::jobs' = machine::jobs, machine::arrival' = machine::arrival, machine::seen' = machine::seen,
    machine::notes' = machine::notes, machine::pumpDue' = machine::pumpDue, machine::passedOver' = machine::passedOver,
    machine::came' = machine::came, machine::outOfOrder' = machine::outOfOrder,
  }
  // Both constants and the number of jobs. Then six integers for each.
  pure def decode(data: List[int]): int -> machine::Job =
    0.range(data[2]).foldl(Map(), (acc, i) => { val p = 3 + i * 6
      acc.put(data[p], { at: PLACES[data[p + 1]], ticket: data[p + 2], age: data[p + 3], turn: 0,
        lent: data[p + 4] == 1, asked: data[p + 5] == 1 }) })
  action restore(data) = all { data[0] == LIMIT, data[1] == SLICES, line' = decode(data), machine::init }
  def matches(data) = decode(data) == line
  action checkpoint = all {
    machine::onThreads(line).size() <= machine::THREADS, machine::lent(line).size() <= LIMIT, become(line),
  }

  def isAt(j, places) = line.keys().contains(j) and line.get(j).at.in(places)
  // It is in line with this place, and has this age.
  action capture_enter(args) = all { not(line.keys().contains(args[0])),
    become(line.put(args[0], { ...machine::newJob("queued", args[1]), age: args[2] })) }
  action capture_leave(args) = all { line.keys().contains(args[0]),
    become(line.keys().exclude(Set(args[0])).mapBy(j => line.get(j))) }
  action capture_over(args) = all { isAt(args[0], Set("first")), become(line.setBy(args[0], job => { ...job, at: "past" })) }
  action capture_gave(args) = all { isAt(args[0], Set("past")), line.get(args[0]).asked or line.get(args[0]).lent,
    become(line.setBy(args[0], job => { ...job, at: "aside", lent: false, asked: false })) }
  action capture_lend(args) = all { isAt(args[0], Set("past")), line.get(args[0]).asked, machine::lent(line).size() < LIMIT,
    become(line.setBy(args[0], job => { ...job, lent: true, asked: false })) }
  action capture_stop(args) = all { isAt(args[0], Set("first", "past")),
    become(line.setBy(args[0], job => { ...job, at: "leaving", asked: false,
      lent: job.lent or SLICES == 1 and machine::lent(line).size() < LIMIT })) }
  // It goes before all others from now on.
  action capture_first(args) = all { line.keys().contains(args[0]), line.get(args[0]).age >= FIRST,
    args[2] == line.get(args[0]).age - FIRST, args[1] == if (line.get(args[0]).ticket >= FIRST) line.get(args[0]).ticket - FIRST else line.get(args[0]).ticket,
    become(line.setBy(args[0], job => { ...job, ticket: args[1], age: args[2] })) }
  // It has a thread now, for a first slice or to go on.
  action capture_given(args) = all { isAt(args[0], Set("queued", "aside")),
    machine::dealt(line).get(args[0]).at == PLACES[args[1]],
    become(line.setBy(args[0], job => { ...job, at: PLACES[args[1]] })) }
  action capture_asked(args) = all { isAt(args[0], Set("past")), not(line.get(args[0]).asked), machine::dealt(line).get(args[0]).asked,
    become(line.setBy(args[0], job => { ...job, asked: true })) }
  // Nothing is left to do. One that need not give way any more is not asked.
  action capture_dealt(args) = all { args == List(),
    machine::dealt(line).keys().forall(j => { val job = machine::dealt(line).get(j)
      job.at == line.get(j).at and (job.asked implies line.get(j).asked) }),
    become(machine::dealt(line)) }
}

module worker_turns {
  // A Mac with two cores has one place, and so two threads that compute.
  import worker_turns_machine(LIMIT = 1, SLICES = true) as one
  import worker_turns_machine(LIMIT = 1, SLICES = false) as whole
  import worker_turns_machine(LIMIT = 2, SLICES = true).*
  import worker_turns_rules(LIMIT = 1, SLICES = 1) as recorded

  // Two long jobs and a short one, as a recording has them.
  run captureTest = recorded::restore(List(1, 1, 0)).then(recorded::capture_enter(List(7, 1, 1))).then(recorded::capture_given(List(7, 1)))
    .then(recorded::capture_dealt(List())).then(recorded::capture_over(List(7))).then(recorded::capture_enter(List(8, 2, 2)))
    .then(recorded::capture_given(List(8, 1))).then(recorded::capture_dealt(List())).then(recorded::capture_enter(List(9, 3, 3)))
    .then(recorded::capture_dealt(List())).then(recorded::capture_over(List(8))).then(recorded::capture_asked(List(8)))
    .then(recorded::capture_dealt(List())).then(recorded::capture_gave(List(8))).then(recorded::capture_given(List(9, 1)))
    .then(recorded::capture_dealt(List())).then(recorded::capture_leave(List(9))).then(recorded::capture_dealt(List()))
    .expect(recorded::matches(List(1, 1, 2, 7, 2, 1, 1, 0, 0, 8, 3, 2, 2, 0, 0)))
  // The job that gave way has no thread while the older one computes.
  run captureOfAWrongTurnTest = recorded::restore(List(1, 1, 2, 7, 2, 1, 1, 0, 0, 8, 3, 2, 2, 0, 0))
    .then(recorded::capture_given(List(8, 2))).fail()

  action start(j) = ask(j).then(pump)
  action turns(j) = passes(j).then(pump)

  // Three long jobs and a short one. It gets its slice while the oldest compute.
  run shortJobPassesLongOnesTest = init.then(start(1)).then(start(2)).then(start(3)).expect(waiting == Set(3) and allInvariants)
    .then(turns(1)).then(turns(2)).expect(jobs.get(3).at == "first").then(turns(3)).expect(asked == Set(3) and allInvariants)
    .then(start(4)).expect(queue == Set(4) and allInvariants)
    .then(givesWay(3)).expect(jobs.get(4).at == "first" and aside == Set(3) and allInvariants)
    .then(ends(4)).expect(held(jobs, "past") == Set(1, 2) and aside == Set(3))
    .then(ends(1)).expect(held(jobs, "past") == Set(2, 3) and allInvariants)

  run twoLongJobsAreLeftAloneTest = init.then(start(1)).then(start(2)).then(passes(2)).then(passes(1))
    .expect(asked == Set() and held(jobs, "past") == Set(1, 2) and allInvariants)

  // An older job wakes. The youngest makes room for it once its slice is over.
  run wokenOldJobTakesItsPlaceTest = init.then(start(1)).then(sleeps(1)).then(start(2)).then(start(3)).then(turns(2)).then(turns(3))
    .then(wakes(1)).expect(jobs.get(1).at == "first").then(passes(1))
    .expect(asked == Set(3) and allInvariants)

  // Two jobs wake again and again. The third was asked for before their last wakes,
  // so it is ahead of them, although the pool starts it later.
  run askedBeforeTheyWokeTest = one::init.then(one::ask(1)).then(one::pump).then(one::passes(1)).then(one::pump)
    .then(one::ask(2)).then(one::pump).then(one::sleeps(2)).then(one::pump).then(one::ask(3)).then(one::pump)
    .then(one::sleeps(3)).then(one::pump).then(one::ask(4)).then(one::pump).then(one::ask(5)).then(one::pump)
    .expect(one::jobs.get(4).at == "first" and one::waiting == Set(5) and one::allInvariants)
    .then(one::wakes(2)).then(one::wakes(3)).then(one::ends(4))
    .expect(one::jobs.get(2).at == "first" and one::queue == Set(3)).then(one::pump)
    .expect(one::queue == Set(3, 5)).then(one::sleeps(2)).then(one::wakes(2))
    .expect(one::jobs.get(5).at == "first" and one::queue == Set(2, 3) and one::allInvariants)

  run longHostCallLendsAThreadTest = init.then(start(1)).then(start(2)).then(turns(1)).then(turns(2)).then(start(3)).then(turns(3))
    .then(start(4)).then(stuck(3)).expect(jobs.get(4).at == "first" and allInvariants)
    .then(givesWay(3)).expect(aside == Set(3) and allInvariants)

  // A quit waits for the youngest, which is away behind two endless jobs. It has a
  // thread from then on, also after it has slept.
  run firstBeforeEndlessJobsTest = init.then(start(1)).then(start(2)).then(turns(1)).then(turns(2)).then(start(3)).then(turns(3)).then(givesWay(3))
    .expect(aside == Set(3)).then(goesFirst(3)).expect(jobs.get(3).at == "aside" and asked == Set(2) and allInvariants)
    .then(givesWay(2)).expect(held(jobs, "past") == Set(1, 3) and aside == Set(2) and allInvariants)
    .then(sleeps(3)).then(wakes(3)).then(passes(3)).expect(asked == Set(2)).then(givesWay(2))
    .expect(held(jobs, "past") == Set(1, 3) and asked == Set() and allInvariants)
  run firstInThePoolTest = one::init.then(one::ask(1)).then(one::pump).then(one::ask(2)).then(one::ask(3)).then(one::goesFirst(3)).then(one::pump)
    .expect(one::waiting == Set(2, 3)).then(one::passes(1)).then(one::pump)
    .expect(one::jobs.get(3).at == "first" and one::waiting == Set(2) and one::allInvariants)

  run stoppedInEachPlaceTest = init.then(start(1)).then(start(2)).then(turns(1)).then(turns(2)).then(start(3)).then(turns(3)).then(givesWay(3))
    .then(start(4)).then(start(5)).then(stop(5)).then(stop(3)).expect(waiting == Set() and aside == Set() and allInvariants)
    .then(stop(1)).expect(jobs.get(1).lent and allInvariants).then(ends(1)).expect(lent(jobs) == Set() and allInvariants)

  // A state is let go behind an endless job, and gives way to it. Jobs start all the same.
  run longForgetHoldsNothingUpTest = one::init.then(one::ask(1)).then(one::pump).then(one::passes(1)).then(one::pump)
    .then(one::evict(2)).then(one::passes(2)).expect(one::asked == Set(2)).then(one::givesWay(2)).then(one::ask(3)).then(one::pump)
    .expect(one::jobs.get(3).at == "first" and one::aside == Set(2) and one::allInvariants)

  // The timer's note comes after the job's own. The pool still knows that it sleeps.
  run lateNotesCountForNothingTest = {
    val s = Map(1 -> { at: "fresh", turn: 0 })
    val slept = heard(s, { job: 1, turn: 0, at: "asleep" })
    val woke = heard(slept, { job: 1, turn: 1, at: "woken" })
    val late = { job: 1, turn: 0, at: "past" }
    init.expect(heard(slept, late) == slept and heard(woke, late) == woke and heard(s, late).get(1).at == "past")
  }

  // Without slices, jobs that nap once and then compute do not take every thread.
  action naps(j) = whole::ask(j).then(whole::pump).then(whole::sleeps(j)).then(whole::pump)
  run wokenJobsLeaveAThreadTest = whole::init.then(naps(1)).then(naps(2)).then(naps(3)).then(naps(4))
    .then(whole::wakes(1)).then(whole::wakes(2)).then(whole::wakes(3)).then(whole::wakes(4)).then(whole::ask(5)).then(whole::pump)
    .expect(whole::onThreads(whole::jobs).size() == 3 and whole::queue == Set(4) and whole::waiting == Set(5) and whole::allInvariants)
    .then(whole::ends(1)).then(whole::ends(2)).then(whole::ends(3)).then(whole::pump)
    .expect(whole::jobs.get(5).at == "first" and whole::allInvariants)

  run oneStartsAboveTheLimitTest = whole::init.then(naps(1)).then(whole::wakes(1)).then(whole::ask(2)).then(whole::pump)
    .expect(whole::jobs.get(2).at == "first").then(whole::sleeps(2)).then(whole::wakes(2)).then(whole::ask(3)).then(whole::pump)
    .expect(whole::waiting == Set(3) and whole::allInvariants).then(whole::sleeps(2)).then(whole::pump)
    .expect(whole::jobs.get(3).at == "first" and whole::allInvariants)
}
