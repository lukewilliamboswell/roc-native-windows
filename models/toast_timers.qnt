/// Dashboard.auto_dismiss_toasts mounts an alarm per visible ToastId.
/// Four successive pushes can fill three slots and leave one waiting.
/// Compare absolute alarms with an independent countdown per visible card.
module toast_timers {
  pure val ids = Set(1, 2, 3, 4)
  var now: int
  var nextId: int
  var visible: Set[int]
  var waiting: Set[int]
  var paused: Set[int]
  var due: int -> int
  var left: int -> int

  action init = all {
    now' = 0, nextId' = 1,
    visible' = Set(), waiting' = Set(), paused' = Set(),
    due' = ids.mapBy(_ => 0),
    left' = ids.mapBy(_ => 0),
  }

  action push = {
    val room = visible.size() < 3
    all {
      nextId <= 4,
      nextId' = nextId + 1, now' = now, paused' = paused,
      visible' = if (room) visible.union(Set(nextId)) else visible,
      waiting' = if (room) waiting else waiting.union(Set(nextId)),
      due' = if (room) due.set(nextId, now + 4000) else due,
      left' = if (room) left.set(nextId, 4000) else left,
    }
  }

  /// The host wakes overdue timers on the next turn. A promoted card
  /// starts then, even when the old alarm and the new delay both say 4000.
  action advance(ms: int): bool = {
    val running = visible.exclude(paused)
    val expired = running.filter(i => due.get(i) <= now + ms)
    val promote = if (expired.size() > 0) waiting else Set()
    all {
      now' = now + ms, nextId' = nextId, paused' = paused,
      visible' = visible.exclude(expired).union(promote),
      waiting' = waiting.exclude(promote),
      due' = ids.mapBy(i =>
        if (promote.contains(i)) now + ms + 4000
        else if (expired.contains(i)) 0 else due.get(i)),
      left' = ids.mapBy(i =>
        if (promote.contains(i)) 4000
        else if (not(running.contains(i))) left.get(i)
        else if (left.get(i) <= ms) 0 else left.get(i) - ms),
    }
  }

  action hover(i: int): bool = {
    val resume = paused.contains(i)
    val remaining = if (left.get(i) < 1200) 1200 else left.get(i)
    all {
      visible.contains(i),
      now' = now, nextId' = nextId, visible' = visible, waiting' = waiting,
      paused' = if (resume) paused.exclude(Set(i)) else paused.union(Set(i)),
      due' = due.set(i, if (resume) now + remaining else 0),
      left' = left.set(i, remaining),
    }
  }

  action step = {
    nondet ms = Set(100, 1100, 1200, 3900, 4000).oneOf()
    nondet i = ids.oneOf()
    any { push, advance(ms), hover(i) }
  }

  val allInvariants = and {
    visible.size() <= 3,
    waiting.size() > 0 implies visible.size() == 3,
    paused.subseteq(visible),
    visible.intersect(waiting) == Set(),
    ids.forall(i => and {
      visible.contains(i) == (left.get(i) > 0),
      if (visible.contains(i) and not(paused.contains(i)))
        due.get(i) == now + left.get(i) else due.get(i) == 0,
    }),
  }

  run staggeredTest = init.then(push).then(advance(3900)).then(push)
    .then(advance(100)).expect(visible == Set(2) and left.get(2) == 3900 and allInvariants)
    .then(advance(3900)).expect(visible == Set() and allInvariants)

  run promotionTest = init.then(push).then(push).then(push).then(push)
    .then(advance(4000)).expect(visible == Set(4) and left.get(4) == 4000 and allInvariants)
    .then(advance(4000)).expect(visible == Set() and allInvariants)

  run hoverGraceTest = init.then(push).then(advance(3900)).then(hover(1))
    .then(advance(4000)).then(hover(1)).then(advance(1100))
    .expect(left.get(1) == 100 and allInvariants)
    .then(advance(100)).expect(visible == Set() and allInvariants)
}
