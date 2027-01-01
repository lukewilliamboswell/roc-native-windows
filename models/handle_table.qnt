// HandleTable in host-handles (`host/crates/host-handles/src/table.rs`). Tokens are
// (index, generation, kind). `slots` holds the slots minted so far. The table
// hands out `freeSlots`, last in first out, before the next unused one, `fresh`.
// Each successful mint or replacement gives the slot a new resource identity.
//
// A handle that moves goes from one table into a message, and from the message
// into the other table. The page sends a request and a job sends an answer by
// the same rules. The sender's slot keeps its kind and has no resource until
// Roc drops the old box. A message can be dropped at any time before a table
// takes it, and then closes what it carries.
module handle_table_rules {
  const CAPACITY: int
  // The most of each kind that one table holds.
  const LIMITS: int -> int
  // The most that all tables hold together, for each kind in MOVES and each
  // other kind that the app limits.
  const APP_LIMITS: int -> int
  // What APP_LIMITS gives for a kind in MOVES that the app does not limit.
  pure val NO_LIMIT = 1000000
  // The kinds that have one holder at a time. The others copy.
  const MOVES: Set[int]
  // Those in MOVES that never leave their table in a message.
  const STAYS: Set[int]
  val LIMITED = APP_LIMITS.keys()
  val VALUES = Set(1, 2, 3)

  type Slot = { generation: int, kind: int, value: int, resource: int, inFlight: int }
  type Token = (int, int, int)
  // What a message or the second instance holds.
  type Item = { kind: int, value: int, resource: int }
  type Reply =
    | Initialized
    | Minted(int)
    | Refused
    | Pinned(int)
    | Unpinned(bool)
    | Routed(bool)
    | Resolved(int)
    | Updated(bool)
    | Drained(List[Token])
    | Discarded
    | OtherMinted(bool)
    | OtherClosed
    | Sent(bool)
    | Received(List[Token])
    | OtherSent
    | OtherReceived(bool)
    | MessageDropped

  var slots: List[Slot]
  var fresh: int
  var freeSlots: List[int]
  var retired: List[Token]
  var liveCount: int
  // Exclusive slots moved in `capture_send` whose old index was not logged.
  var movedCount: int
  // What the app's second instance holds of the kinds with a limit.
  var elsewhere: List[Item]
  // The messages that no table has taken yet.
  var sent: List[List[Item]]
  // The tokens whose resource went into a message.
  var given: Set[Token]
  // The app's count of each kind with a limit.
  var opened: int -> int
  var releases: int -> int
  var reply: Reply

  val indexes = slots.indices()
  val kinds = LIMITS.keys()
  val occupied = indexes.filter(index => slots[index].resource != 0)
  // Roc has the box, or dropped it since the last drain. A slot whose resource
  // moved away is still one of these.
  val boxed = indexes.filter(index => slots[index].kind != 0)
  val pending = retired.indices().map(i => retired[i]._1)

  pure def empty(generation) = { generation: generation, kind: 0, value: 0, resource: 0, inFlight: 0 }
  def tokenAt(index) = (index, slots[index].generation, slots[index].kind)
  def count(kind) = occupied.filter(index => slots[index].kind == kind).size()
  // What an operation finds. Roc can drop the box as it reads the token for a
  // call, so a dropped handle is found until it closes.
  def open(token, kind) =
    if (token._1.in(occupied))
      if (token == tokenAt(token._1) and token._3 == kind) slots[token._1].value else 0
    else 0
  def resolve(token, kind) = if (token._1.in(pending)) 0 else open(token, kind)

  action init = all {
    slots' = List(),
    fresh' = 0,
    freeSlots' = List(),
    retired' = List(),
    liveCount' = 0,
    movedCount' = 0,
    elsewhere' = List(),
    sent' = List(),
    given' = Set(),
    opened' = LIMITED.mapBy(_ => 0),
    releases' = Map(),
    reply' = Initialized,
  }

  def mintIndex(kind) =
    if (not(kind.in(kinds)) or count(kind) >= LIMITS.get(kind)) -1
    else if (freeSlots.length() > 0) freeSlots[freeSlots.length() - 1]
    else if (fresh < CAPACITY) fresh else -1
  def generationAt(index) = if (index < slots.length()) slots[index].generation else 0

  def appHasRoom(kind) = not(kind.in(LIMITED)) or opened.get(kind) < APP_LIMITS.get(kind)
  def countOne(kind) = if (kind.in(LIMITED)) opened.setBy(kind, n => n + 1) else opened
  // The app's count after these slots close.
  def countWithout(affected) = affected.fold(opened, (counts, index) =>
    if (index.in(occupied) and slots[index].kind.in(LIMITED)) counts.setBy(slots[index].kind, n => n - 1) else counts)

  action keepMoves = all { elsewhere' = elsewhere, sent' = sent, given' = given, movedCount' = movedCount }

  action unchanged = all {
    slots' = slots,
    fresh' = fresh,
    freeSlots' = freeSlots,
    retired' = retired,
    keepMoves,
    opened' = opened,
    liveCount' = liveCount,
    releases' = releases,
  }

  // The table has room, and the other instances have used up the app's limit.
  action mintRefused(kind) = all { mintIndex(kind) != -1, not(appHasRoom(kind)), unchanged, reply' = Refused }

  // The rest of the app acts, and this table keeps its slots.
  action thisTableKeeps = all {
    slots' = slots,
    fresh' = fresh,
    freeSlots' = freeSlots,
    retired' = retired,
    liveCount' = liveCount,
    movedCount' = movedCount,
  }

  def has(items, kind) = items.select(thing => thing.kind == kind).length()
  // The app's count and the closes after these resources close.
  def countWithoutItems(items) = items.foldl(opened, (counts, thing) => counts.setBy(thing.kind, n => n - 1))
  def closed(items) = items.foldl(releases, (calls, thing) => calls.setBy(thing.resource, n => n + 1))
  def sentWithout(at) = sent.slice(0, at).concat(sent.slice(at + 1, sent.length()))

  // The second instance opens a handle, if its own limit and the app's allow.
  action otherMints(kind) = {
    val fits = has(elsewhere, kind) < LIMITS.get(kind) and appHasRoom(kind)
    val resource = releases.keys().size() + 1
    all {
      thisTableKeeps,
      elsewhere' = if (fits) elsewhere.append({ kind: kind, value: 1, resource: resource }) else elsewhere,
      sent' = sent,
      given' = given,
      opened' = if (fits) countOne(kind) else opened,
      releases' = if (fits) releases.put(resource, 0) else releases,
      reply' = OtherMinted(fits),
    }
  }

  // It closes what it got last.
  action otherCloses = all {
    elsewhere.length() > 0,
    thisTableKeeps,
    elsewhere' = elsewhere.slice(0, elsewhere.length() - 1),
    sent' = sent,
    given' = given,
    opened' = countWithoutItems(elsewhere.slice(elsewhere.length() - 1, elsewhere.length())),
    releases' = closed(elsewhere.slice(elsewhere.length() - 1, elsewhere.length())),
    reply' = OtherClosed,
  }

  def inFlight(index) = slots[index].inFlight

  // An operation keeps its resource open until it ends.
  action pin(token, kind) = {
    val found = open(token, kind)
    all {
      slots' = if (found == 0) slots else slots.replaceAt(token._1, { ...slots[token._1], inFlight: inFlight(token._1) + 1 }),
      fresh' = fresh,
      freeSlots' = freeSlots,
      retired' = retired,
      keepMoves,
      opened' = opened,
      liveCount' = liveCount,
      releases' = releases,
      reply' = Pinned(found),
    }
  }

  def closesAtUnpin(index) = inFlight(index) == 1 and index.in(pending) and slots[index].kind.in(MOVES)

  // The last operation closes what Roc dropped meanwhile. A file still waits
  // for the next drain.
  action unpin(index) = {
    val closes = closesAtUnpin(index)
    all {
      index.in(occupied) and inFlight(index) > 0,
      slots' = if (closes) clear(Set(index)) else slots.replaceAt(index, { ...slots[index], inFlight: inFlight(index) - 1 }),
      fresh' = fresh,
      freeSlots' = if (closes) freeSlots.append(index) else freeSlots,
      retired' = if (closes) retired.select(token => token._1 != index) else retired,
      keepMoves,
      opened' = if (closes) countWithout(Set(index)) else opened,
      liveCount' = if (closes) liveCount - 1 else liveCount,
      releases' = if (closes) markReleased(Set(index)) else releases,
      reply' = Unpinned(closes),
    }
  }

  action mint(kind, value) = {
    val index = mintIndex(kind)
    val fits = index != -1
    val reused = fits and freeSlots.length() > 0
    all {
      kind.in(kinds),
      not(fits) or appHasRoom(kind),
      value.in(VALUES),
      slots' = if (fits)
        (if (index < slots.length()) slots else slots.append(empty(0)))
          .replaceAt(index, { generation: generationAt(index) + 1,
                              kind: kind, value: value, resource: releases.keys().size() + 1, inFlight: 0 })
        else slots,
      fresh' = if (fits and not(reused)) fresh + 1 else fresh,
      freeSlots' = if (reused) freeSlots.slice(0, freeSlots.length() - 1) else freeSlots,
      retired' = retired,
      keepMoves,
      opened' = if (fits) countOne(kind) else opened,
      liveCount' = if (fits) liveCount + 1 else liveCount,
      releases' = if (fits) releases.put(releases.keys().size() + 1, 0) else releases,
      reply' = Minted(index),
    }
  }

  // -1 is outside the table. An inside address must point to a live box.
  action route(index) = all {
    index == -1 or (index.in(boxed) and not(index.in(pending))),
    slots' = slots,
    fresh' = fresh,
    freeSlots' = freeSlots,
    retired' = if (index == -1) retired else retired.append(tokenAt(index)),
    keepMoves,
    opened' = opened,
    liveCount' = liveCount,
    releases' = releases,
    reply' = Routed(index != -1),
  }

  action held(token, kind) = all {
    slots' = slots,
    fresh' = fresh,
    freeSlots' = freeSlots,
    retired' = retired,
    keepMoves,
    opened' = opened,
    liveCount' = liveCount,
    releases' = releases,
    reply' = Resolved(resolve(token, kind)),
  }

  action update(token, kind, value) = {
    val found = resolve(token, kind) != 0
    val index = token._1
    all {
      value.in(VALUES),
      not(found) or inFlight(index) == 0,
      slots' = if (found) slots.replaceAt(index, { ...slots[index], value: value,
                                                    resource: releases.keys().size() + 1 }) else slots,
      fresh' = fresh,
      freeSlots' = freeSlots,
      retired' = retired,
      keepMoves,
      opened' = opened,
      liveCount' = liveCount,
      releases' = if (found)
        releases.put(releases.keys().size() + 1, 0)
          .put(slots[index].resource, releases.get(slots[index].resource) + 1)
        else releases,
      reply' = Updated(found),
    }
  }

  def clear(affected) = affected.fold(slots, (list, index) =>
    list.replaceAt(index, empty(list[index].generation)))
  // A slot whose resource moved away has nothing to close.
  def markReleased(affected) = affected.intersect(occupied).fold(releases, (calls, index) =>
    calls.put(slots[index].resource, calls.get(slots[index].resource) + 1))

  // Release the retired slots that are ready, in the order that Roc dropped them.
  action releaseRetired(ready: int => bool): bool = {
    val gone = retired.select(token => ready(token._1))
    all {
      slots' = clear(pending.filter(ready)),
      fresh' = fresh,
      freeSlots' = gone.foldl(freeSlots, (free, token) => free.append(token._1)),
      retired' = retired.select(token => not(ready(token._1))),
      keepMoves,
      opened' = countWithout(pending.filter(ready)),
      liveCount' = liveCount - gone.length(),
      releases' = markReleased(pending.filter(ready)),
      reply' = Drained(gone),
    }
  }

  // A message takes all of its handles or none. A handle goes once, while it is
  // open and no operation uses it. Roc can have dropped the box by then.
  def canSend(chosen) =
    chosen.indices().map(i => chosen[i]).size() == chosen.length() and
    chosen.indices().forall(i =>
      chosen[i]._3.in(MOVES) and open(chosen[i], chosen[i]._3) != 0 and inFlight(chosen[i]._1) == 0)
  def slotsWithoutSent(chosen) = chosen.foldl(slots, (list, token) =>
    list.replaceAt(token._1, { ...list[token._1], value: 0, resource: 0 }))
  def givenWith(chosen) = given.union(chosen.indices().map(i => chosen[i]))
  def itemsOf(chosen) = chosen.foldl(List(), (items, token) => items.append(
    { kind: token._3, value: slots[token._1].value, resource: slots[token._1].resource }))

  action send(chosen) = {
    val fits = canSend(chosen)
    all {
      slots' = if (fits) slotsWithoutSent(chosen) else slots,
      fresh' = fresh,
      freeSlots' = freeSlots,
      retired' = retired,
      liveCount' = liveCount,
      movedCount' = movedCount,
      elsewhere' = elsewhere,
      sent' = if (fits) sent.append(itemsOf(chosen)) else sent,
      given' = if (fits) givenWith(chosen) else given,
      opened' = opened,
      releases' = releases,
      reply' = Sent(fits),
    }
  }

  // The app counted these already, so only the table's own room matters.
  def hasRoom(wanted) = liveCount + wanted.length() <= CAPACITY and
    kinds.forall(kind => count(kind) + wanted.select(k => k == kind).length() <= LIMITS.get(kind))
  // The table after each item took the next place.
  def placed(items) = items.foldl({ slots: slots, fresh: fresh, free: freeSlots, tokens: List() }, (table, thing) => {
    val reused = table.free.length() > 0
    val index = if (reused) table.free[table.free.length() - 1] else table.fresh
    val list = if (index < table.slots.length()) table.slots else table.slots.append(empty(0))
    val generation = list[index].generation + 1
    {
      slots: list.replaceAt(index, { generation: generation, kind: thing.kind, value: thing.value,
                                     resource: thing.resource, inFlight: 0 }),
      fresh: if (reused) table.fresh else table.fresh + 1,
      free: if (reused) table.free.slice(0, table.free.length() - 1) else table.free,
      tokens: table.tokens.append((index, generation, thing.kind)),
    }
  })

  // With no room for all of a message, it stays as it is.
  action receive(at) = all {
    0 <= at and at < sent.length(),
    val fits = hasRoom(sent[at].foldl(List(), (list, thing) => list.append(thing.kind)))
    val after = placed(if (fits) sent[at] else List())
    all {
      slots' = after.slots,
      fresh' = after.fresh,
      freeSlots' = after.free,
      retired' = retired,
      liveCount' = liveCount + after.tokens.length(),
      movedCount' = movedCount,
      elsewhere' = elsewhere,
      sent' = if (fits) sentWithout(at) else sent,
      given' = given,
      opened' = opened,
      releases' = releases,
      reply' = Received(after.tokens),
    },
  }

  // The second instance sends what it got last.
  action otherSends(number) = all {
    0 < number and number <= elsewhere.length(),
    thisTableKeeps,
    elsewhere' = elsewhere.slice(0, elsewhere.length() - number),
    sent' = sent.append(elsewhere.slice(elsewhere.length() - number, elsewhere.length())),
    given' = given,
    opened' = opened,
    releases' = releases,
    reply' = OtherSent,
  }

  action otherReceives(at) = all {
    0 <= at and at < sent.length(),
    val fits = LIMITED.forall(kind => has(elsewhere, kind) + has(sent[at], kind) <= LIMITS.get(kind))
    all {
      thisTableKeeps,
      elsewhere' = if (fits) elsewhere.concat(sent[at]) else elsewhere,
      sent' = if (fits) sentWithout(at) else sent,
      given' = given,
      opened' = opened,
      releases' = releases,
      reply' = OtherReceived(fits),
    },
  }

  // A request was cancelled in the queue, a job stopped before it took one, or
  // an answer came too late.
  action dropMessage(at) = all {
    0 <= at and at < sent.length(),
    thisTableKeeps,
    elsewhere' = elsewhere,
    sent' = sentWithout(at),
    given' = given,
    opened' = countWithoutItems(sent[at]),
    releases' = closed(sent[at]),
    reply' = MessageDropped,
  }

  def idle(index) = inFlight(index) == 0
  def closable(index) = idle(index) and slots[index].kind.in(MOVES)

  // The call returned, and no operation outlives it.
  action drainReleased = all { indexes.forall(index => idle(index)), releaseRetired(_ => true) }
  // The job calls the host, or an operation has just ended.
  action closeDropped = releaseRetired(index => closable(index))

  action discard = all {
    slots' = clear(boxed),
    fresh' = 0,
    freeSlots' = List(),
    retired' = List(),
    keepMoves,
    opened' = countWithout(boxed),
    liveCount' = 0,
    releases' = markReleased(boxed),
    reply' = Discarded,
  }

  // Capture helpers for Windows `host-handles` (`table.rs`) transitions:
  // - `mint`: [index, kind, owner_code]
  // - `mintRefused`: [limit]
  // - `send`: [sent_index, kind, owner_code]
  // - `sendRefused`: [token_index, kind, owner_code]
  // - `releaseUnsent`: [index, kind, owner_code]
  pure def ints(token) = List(token._1, token._2, token._3)
  pure def bit(on) = if (on) 1 else 0
  pure def ensureSlot(list: List[Slot], index: int): List[Slot] =
    if (index < list.length()) list
    else 0.range(index + 1 - list.length()).foldl(list, (acc, _) => acc.append(empty(0)))
  pure def placeSlot(list: List[Slot], index: int, kind: int, res: int): List[Slot] = {
    val grown = ensureSlot(list, index)
    grown.replaceAt(index, { generation: grown[index].generation + 1, kind: kind, value: 1, resource: res, inFlight: 0 })
  }

  action capture_mint(args) = {
    val index = args[0]
    val kind = args[1]
    val owner = args[2]
    val wasOccupied = index.in(occupied)
    val res = releases.keys().size() + 1
    all {
      args.length() == 3,
      0 <= index and index < CAPACITY,
      kind.in(kinds),
      0 <= owner and owner <= 2,
      not(wasOccupied) or (kind.in(MOVES) and movedCount > 0),
      liveCount - movedCount < CAPACITY,
      count(kind) - (if (kind.in(MOVES)) movedCount else 0) < LIMITS.get(kind),
      slots' = placeSlot(slots, index, kind, res),
      fresh' = if (index + 1 > fresh) index + 1 else fresh,
      freeSlots' = freeSlots.select(i => i != index),
      retired' = retired,
      liveCount' = if (wasOccupied) liveCount else liveCount + 1,
      movedCount' = if (wasOccupied) movedCount - 1 else movedCount,
      elsewhere' = elsewhere,
      sent' = sent,
      given' = given,
      opened' = countOne(kind),
      releases' = releases.put(res, 0),
      reply' = Minted(index),
    }
  }

  action capture_mintRefused(args) = all {
    args.length() == 1 and args[0] > 0,
    unchanged,
    reply' = Refused,
  }

  action capture_pin(args) = {
    val token = (args[0], args[1], args[2])
    all { args[4] == bit(open(token, args[3]) != 0), pin(token, args[3]) }
  }

  action capture_unpin(args) = all {
    args[0].in(occupied) and args == ints(tokenAt(args[0])).append(bit(closesAtUnpin(args[0]))),
    unpin(args[0]),
  }

  pure def tokensOf(args) = 0.range(args.length() / 3).foldl(List(), (list, i) =>
    list.append((args[3 * i], args[3 * i + 1], args[3 * i + 2])))

  // Windows `KindTable::send` emits `[sent_index, kind, owner_code]`.
  action capture_send(args) = {
    val index = args[0]
    val kind = args[1]
    val owner = args[2]
    val wasOccupied = index.in(occupied)
    val exclusive = kind.in(MOVES)
    val res = releases.keys().size() + 1
    all {
      args.length() == 3,
      0 <= index and index < CAPACITY,
      kind.in(kinds),
      0 <= owner and owner <= 2,
      count(kind) > 0,
      if (exclusive) (not(wasOccupied) or movedCount > 0) else not(wasOccupied),
      exclusive or (liveCount - movedCount < CAPACITY and count(kind) < LIMITS.get(kind)),
      slots' = placeSlot(slots, index, kind, res),
      fresh' = if (index + 1 > fresh) index + 1 else fresh,
      freeSlots' = freeSlots.select(i => i != index),
      retired' = retired,
      liveCount' = if (wasOccupied) liveCount else liveCount + 1,
      movedCount' = if (exclusive) (if (wasOccupied) movedCount else movedCount + 1) else movedCount,
      elsewhere' = elsewhere,
      sent' = sent,
      given' = given,
      opened' = if (exclusive) opened else countOne(kind),
      releases' = releases.put(res, 0),
      reply' = Sent(true),
    }
  }

  action capture_sendRefused(args) = all {
    args.length() == 3,
    0 <= args[0] and args[0] < CAPACITY,
    args[1].in(kinds),
    0 <= args[2] and args[2] <= 2,
    unchanged,
    reply' = Sent(false),
  }

  // The host records each handle of a message as it takes its place.
  action capture_receive(args) = {
    val after = placed(List({ kind: args[0], value: 1, resource: releases.keys().size() + 1 }))
    all {
      args[0].in(MOVES.exclude(STAYS)) and hasRoom(List(args[0])) and args == List(args[0], after.tokens[0]._1, after.tokens[0]._2),
      slots' = after.slots,
      fresh' = after.fresh,
      freeSlots' = after.free,
      retired' = retired,
      liveCount' = liveCount + 1,
      keepMoves,
      opened' = countOne(args[0]),
      releases' = releases.put(releases.keys().size() + 1, 0),
      reply' = Received(after.tokens),
    }
  }

  action capture_receiveRefused(args) = all { not(hasRoom(args)), unchanged, reply' = Received(List()) }

  // The host records this only when something closed.
  action capture_closeDropped(args) = {
    val gone = retired.select(token => closable(token._1))
    all { gone.length() > 0, args == gone.foldl(List(), (flat, token) => flat.concat(ints(token))), closeDropped }
  }

  // The boxes that Roc dropped since the last action, in one step.
  action capture_route(args) = {
    val dropped = tokensOf(args)
    val places = dropped.indices().map(i => dropped[i]._1)
    all {
      args.length() > 0,
      places.size() == dropped.length(),
      dropped.indices().forall(i =>
        dropped[i]._1.in(boxed) and not(dropped[i]._1.in(pending)) and dropped[i] == tokenAt(dropped[i]._1)),
      slots' = slots,
      fresh' = fresh,
      freeSlots' = freeSlots,
      retired' = retired.concat(dropped),
      keepMoves,
      opened' = opened,
      liveCount' = liveCount,
      releases' = releases,
      reply' = Routed(true),
    }
  }

  action capture_held(args) = {
    val token = (args[0], args[1], args[2])
    all {
      args[3].in(kinds),
      args[4] == bit(resolve(token, args[3]) != 0),
      held(token, args[3]),
    }
  }

  action capture_update(args) = {
    val token = (args[0], args[1], args[2])
    val found = resolve(token, args[3]) != 0
    all {
      args[3].in(kinds),
      args[4] == bit(found),
      if (args[5] == 1) all { found, update(token, args[3], 1) }
      else all { args[5] == 0, slots' = slots, fresh' = fresh, freeSlots' = freeSlots, retired' = retired,
                 keepMoves,
                 opened' = opened,
                 liveCount' = liveCount, releases' = releases, reply' = Updated(found) },
    }
  }

  action capture_drainReleased(args) = all {
    args == retired.foldl(List(), (flat, token) => flat.concat(ints(token))),
    drainReleased,
  }

  // Windows `KindTable::reap` emits `[index, kind, owner_code]`.
  action capture_releaseUnsent(args) = {
    val index = args[0]
    val kind = args[1]
    val owner = args[2]
    all {
      args.length() == 3,
      0 <= owner and owner <= 2,
      index.in(occupied) and not(index.in(pending)),
      slots[index].kind == kind,
      slots' = clear(Set(index)),
      fresh' = fresh,
      freeSlots' = freeSlots.append(index),
      retired' = retired,
      keepMoves,
      opened' = countWithout(Set(index)),
      liveCount' = liveCount - 1,
      releases' = markReleased(Set(index)),
      reply' = reply,
    }
  }

  action capture_discard(args) = all { args == List(), discard }

  // Force the final recorded action through the left side of then so an
  // unclosed window still reports a disabled action at its own source line.
  action checkpoint = all {
    slots' = slots,
    fresh' = fresh,
    freeSlots' = freeSlots,
    retired' = retired,
    keepMoves,
    opened' = opened,
    liveCount' = liveCount,
    releases' = releases,
    reply' = reply,
  }

  def matches(state) = state == slots.foldl(List(CAPACITY, slots.length()), (flat, slot) =>
    flat.append(slot.generation).append(slot.kind).append(slot.inFlight).append(bit(slot.resource != 0)))
    .append(fresh).append(freeSlots.length()).concat(freeSlots)
    .concat(retired.foldl(List(), (list, token) => list.append(token._1)))

  action restore(state) = {
    val used = state[1]
    val dataStart = 4 * used + 4
    val minted = state[dataStart - 2]
    val nFree = state[dataStart - 1]
    val free = state.slice(dataStart, dataStart + nFree)
    val queued = state.slice(dataStart + nFree, state.length())
    val restored = 0.range(used).foldl(List(), (list, i) => {
      val generation = state[4 * i + 2]
      val kind = state[4 * i + 3]
      list.append(if (kind == 0) empty(generation)
                  else if (state[4 * i + 5] == 0) { ...empty(generation), kind: kind }
                  else { generation: generation, kind: kind, value: 1, resource: i + 1, inFlight: state[4 * i + 4] })
    })
    val known = restored.indices()
    val freeSet = free.indices().map(i => free[i])
    val vacantSet = freeSet.union(known.filter(i => i >= minted))
    def heldOf(kind) = known.filter(i => restored[i].kind == kind and restored[i].resource != 0).size()
    val queuedSet = queued.indices().map(i => queued[i])
    all {
      state[0] == CAPACITY,
      0 <= minted and minted <= used and used <= CAPACITY,
      freeSet.size() == nFree and queuedSet.size() == queued.length(),
      freeSet.forall(i => 0 <= i and i < minted),
      queuedSet.subseteq(known.exclude(vacantSet)),
      known.forall(i =>
        0 < restored[i].generation and restored[i].generation < 1099511627776 and state[4 * i + 4] >= 0 and
        0 <= state[4 * i + 5] and state[4 * i + 5] <= 1 and
        (if (i.in(vacantSet)) restored[i].kind == 0 and state[4 * i + 4] == 0 and state[4 * i + 5] == 0
         else restored[i].kind.in(kinds) and
           (state[4 * i + 5] == 1 or restored[i].kind.in(MOVES) and state[4 * i + 4] == 0))),
      kinds.forall(kind => heldOf(kind) <= LIMITS.get(kind)),
      slots' = restored,
      fresh' = minted,
      freeSlots' = free,
      retired' = queued.foldl(List(), (list, i) =>
        list.append((i, restored[i].generation, restored[i].kind))),
      elsewhere' = List(),
      sent' = List(),
      given' = Set(),
      opened' = LIMITED.mapBy(kind => heldOf(kind)),
      liveCount' = minted - nFree,
      movedCount' = 0,
      releases' = known.fold(Map(), (calls, i) => calls.put(i + 1, bit(restored[i].resource == 0))),
      reply' = Initialized,
    }
  }

  val tokens = indexes.fold(Set(), (seen, index) =>
    0.to(slots[index].generation).fold(seen, (atIndex, generation) =>
      atIndex.union(kinds.map(kind => (index, generation, kind)))))

  // What a sender can name in a message.
  val movable = boxed.map(index => tokenAt(index)).filter(token => token._3.in(MOVES))

  action step = any {
    nondet kind = kinds.oneOf()
    nondet value = VALUES.oneOf()
    mint(kind, value),
    nondet index = boxed.exclude(pending).union(Set(-1)).oneOf()
    route(index),
    nondet token = tokens.oneOf()
    nondet kind = kinds.oneOf()
    held(token, kind),
    nondet token = tokens.oneOf()
    nondet kind = kinds.oneOf()
    nondet value = VALUES.oneOf()
    update(token, kind, value),
    drainReleased,
    closeDropped,
    discard,
    nondet kind = kinds.oneOf()
    mintRefused(kind),
    nondet kind = LIMITED.oneOf()
    otherMints(kind),
    otherCloses,
    // The same handle twice is refused.
    nondet chosen = movable.map(token => List(token))
      .union(tuples(movable, movable).map(((a, b)) => List(a, b))).oneOf()
    send(chosen),
    nondet chosen = tokens.filter(token => token._3.in(MOVES)).map(token => List(token))
      .union(tuples(movable, tokens).filter(((a, b)) => b._3.in(MOVES)).map(((a, b)) => List(a, b))).oneOf()
    send(chosen),
    nondet at = sent.indices().oneOf()
    receive(at),
    nondet number = 1.to(elsewhere.length()).oneOf()
    otherSends(number),
    nondet at = sent.indices().oneOf()
    otherReceives(at),
    nondet at = sent.indices().oneOf()
    dropMessage(at),
    nondet token = tokens.oneOf()
    nondet kind = kinds.oneOf()
    all { open(token, kind) == 0 or inFlight(token._1) < 2, pin(token, kind) },
    nondet index = occupied.filter(i => inFlight(i) > 0).oneOf()
    unpin(index),
  }

  val invLiveCountMatches = liveCount == boxed.size()
  val invStaleTokenNeverResolves = tokens.forall(token => kinds.forall(kind =>
    (token._2 != slots[token._1].generation or not(token._1.in(occupied)))
      implies resolve(token, kind) == 0))
  val invWrongKindNeverResolves = tokens.forall(token => kinds.forall(kind =>
    (token._3 != kind or token._3 != slots[token._1].kind) implies resolve(token, kind) == 0))
  val invRetiredKeptUntilDrain = pending.forall(index =>
    index.in(boxed) and (index.in(occupied) implies releases.get(slots[index].resource) == 0) and
    resolve(tokenAt(index), slots[index].kind) == 0)
  val invNoReuseBeforeDrain = retired.indices().forall(i =>
    retired[i] == tokenAt(retired[i]._1) and
    not(retired[i]._1.in(freeSlots.indices().map(j => freeSlots[j]))))
  def itemsHold(items, resource) = items.select(thing => thing.resource == resource).length()
  def holders(resource) = occupied.filter(index => slots[index].resource == resource).size()
    + itemsHold(elsewhere, resource) + sent.foldl(0, (n, items) => n + itemsHold(items, resource))
  // One table or one message has a resource until it closes, once.
  val invExclusiveOneHolder = releases.keys().forall(resource => holders(resource) <= 1)
  val invReleasedOnce = releases.keys().forall(resource =>
    releases.get(resource) == (if (holders(resource) > 0) 0 else 1))
  val invNoLeakAtQuiescence = (occupied == Set() and elsewhere == List() and sent == List()) implies
    releases.keys().forall(resource => releases.get(resource) == 1)
  // The sender's token stays dead, also when the slot is used again.
  val invNoUseAfterMove = given.forall(token => kinds.forall(kind => open(token, kind) == 0))
  val invMovedHoldsNoResource = boxed.exclude(occupied).forall(index =>
    slots[index].kind.in(MOVES) and slots[index].value == 0 and slots[index].inFlight == 0)
  val invKindLimitRespected = kinds.forall(kind => count(kind) <= LIMITS.get(kind))
  val invCapacityRespected =
    fresh <= slots.length() and slots.length() <= CAPACITY and
    0 <= liveCount and liveCount + freeSlots.length() == fresh
  val invFreeListConsistent =
    freeSlots.indices().map(i => freeSlots[i]).size() == freeSlots.length() and
    freeSlots.indices().forall(i =>
      0 <= freeSlots[i] and freeSlots[i] < fresh and not(freeSlots[i].in(boxed))) and
    boxed.forall(index => index < fresh)
  val invAppCountIsWhatTablesHold = LIMITED.forall(kind =>
    opened.get(kind) == count(kind) + has(elsewhere, kind) + sent.foldl(0, (n, items) => n + has(items, kind)))
  val invAppLimitRespected = LIMITED.forall(kind => opened.get(kind) <= APP_LIMITS.get(kind))
  // No operation finds a handle that closed.
  val invStaleTokenRefused = tokens.forall(token => kinds.forall(kind =>
    open(token, kind) != 0 implies token == tokenAt(token._1) and releases.get(slots[token._1].resource) == 0))
  // An operation holds a resource that is still open, whatever Roc dropped.
  val invNoCloseUnderOperation = indexes.forall(index =>
    inFlight(index) >= 0 and (inFlight(index) > 0 implies
      index.in(occupied) and releases.get(slots[index].resource) == 0))
  // After a close, what is left is a file or has an operation in flight.
  val invDroppedClosesByNextCall = match reply {
    | Drained(_) => pending.forall(index => not(closable(index)))
    | _ => true
  }

  val allInvariants = and {
    invLiveCountMatches,
    invStaleTokenNeverResolves,
    invWrongKindNeverResolves,
    invRetiredKeptUntilDrain,
    invNoReuseBeforeDrain,
    invExclusiveOneHolder,
    invReleasedOnce,
    invNoLeakAtQuiescence,
    invNoUseAfterMove,
    invMovedHoldsNoResource,
    invKindLimitRespected,
    invAppCountIsWhatTablesHold,
    invAppLimitRespected,
    invStaleTokenRefused,
    invNoCloseUnderOperation,
    invDroppedClosesByNextCall,
    invCapacityRespected,
    invFreeListConsistent,
  }
}

module handle_table {
  import handle_table_rules(CAPACITY = 3, LIMITS = Map(1 -> 3, 2 -> 2), APP_LIMITS = Map(2 -> 3), MOVES = Set(2), STAYS = Set()).*

  run fullTableTest = init
    .then(mint(1, 1)).then(mint(1, 2)).then(mint(1, 3))
    .then(mint(1, 1)).expect(reply == Minted(-1))
    .then(route(0)).expect(reply == Routed(true))
    .then(mint(1, 1)).expect(reply == Minted(-1))
    .then(drainReleased).expect(reply == Drained(List((0, 1, 1))))
    .then(mint(1, 1)).expect(reply == Minted(0) and liveCount == 3 and allInvariants)

  run staleAfterReuseTest = init
    .then(mint(1, 1)).expect(reply == Minted(0))
    .then(route(0)).then(held((0, 1, 1), 1)).expect(reply == Resolved(0) and invRetiredKeptUntilDrain)
    .then(update((0, 1, 1), 1, 3)).expect(reply == Updated(false))
    .then(drainReleased).expect(reply == Drained(List((0, 1, 1))))
    .then(mint(1, 2)).expect(reply == Minted(0))
    .then(held((0, 1, 1), 1)).expect(reply == Resolved(0))
    .then(update((0, 1, 1), 1, 3)).expect(reply == Updated(false))
    .then(held((0, 2, 1), 1)).expect(reply == Resolved(2) and allInvariants)

  run wrongKindTest = init
    .then(mint(1, 1))
    .then(held((0, 1, 1), 2)).expect(reply == Resolved(0))
    .then(update((0, 1, 1), 2, 3)).expect(reply == Updated(false))
    .then(held((0, 1, 2), 2)).expect(reply == Resolved(0))
    .then(held((0, 1, 1), 1)).expect(reply == Resolved(1) and allInvariants)

  run kindLimitTest = init
    .then(mint(2, 1)).then(mint(2, 2))
    .then(mint(2, 3)).expect(reply == Minted(-1))
    .then(mint(1, 3)).expect(reply == Minted(2) and allInvariants)

  run discardTest = init
    .then(mint(1, 1)).then(mint(2, 2))
    .then(route(0)).then(discard)
    .expect(reply == Discarded and liveCount == 0 and releases == Map(1 -> 1, 2 -> 1))
    .then(drainReleased).expect(reply == Drained(List()))
    .then(mint(1, 3)).expect(reply == Minted(0))
    .then(held((0, 1, 1), 1)).expect(reply == Resolved(0) and allInvariants)

  run dropMidJobClosesAtNextCallTest = init
    .then(mint(1, 1)).then(mint(2, 2))
    .then(route(0)).then(route(1))
    .then(closeDropped).expect(reply == Drained(List((1, 1, 2))) and liveCount == 1)
    .then(held((1, 1, 2), 2)).expect(reply == Resolved(0))
    .then(drainReleased).expect(reply == Drained(List((0, 1, 1))) and allInvariants)

  run stopBetweenDropAndNextCallClosesOnceTest = init
    .then(mint(2, 1)).then(pin((0, 1, 2), 2)).then(route(0))
    .then(discard).expect(releases == Map(1 -> 1) and liveCount == 0)
    .then(closeDropped).expect(reply == Drained(List()) and releases == Map(1 -> 1) and allInvariants)

  run appLimitSharedTest = init
    .then(otherMints(2)).then(otherMints(2)).expect(reply == OtherMinted(true))
    .then(mint(2, 1)).expect(reply == Minted(0))
    .then(mintRefused(2)).expect(reply == Refused)
    .then(mint(1, 1)).expect(reply == Minted(1))
    .then(otherCloses).then(mint(2, 2)).expect(reply == Minted(2))
    .then(otherMints(2)).expect(reply == OtherMinted(false) and allInvariants)

  // A drop closes at the next call, and gives its place to the other instance.
  run dropLetsOtherInstanceOpenTest = init
    .then(mint(2, 1)).then(mint(2, 2)).then(otherMints(2))
    .then(route(0)).then(otherMints(2)).expect(reply == OtherMinted(false))
    .then(closeDropped).then(otherMints(2)).expect(reply == OtherMinted(true) and allInvariants)

  // Roc's last use of a box is the read of the token for the call, so the drop
  // comes before the call's operation, which still finds the resource.
  run dropBeforeTheCallThatUsesItTest = init
    .then(mint(2, 1)).then(mint(2, 2))
    .then(route(0)).then(route(1))
    .then(pin((0, 1, 2), 2)).expect(reply == Pinned(1))
    .then(closeDropped).expect(reply == Drained(List((1, 1, 2))) and releases == Map(1 -> 0, 2 -> 1))
    .then(unpin(0)).expect(reply == Unpinned(true) and releases == Map(1 -> 1, 2 -> 1))
    .then(pin((0, 1, 2), 2)).expect(reply == Pinned(0) and allInvariants)

  run dropWhileOperationInFlightTest = init
    .then(mint(2, 1))
    .then(pin((0, 1, 2), 2)).expect(reply == Pinned(1))
    .then(route(0))
    .then(closeDropped).expect(reply == Drained(List()) and releases == Map(1 -> 0))
    .then(unpin(0)).expect(reply == Unpinned(true) and releases == Map(1 -> 1) and allInvariants)

  // The page sends a handle and a job answers with it. The page's old copy is
  // dead and the answer is a new handle. Dropping the old one closes nothing.
  run sentHandleDeadOnPageAnswerIsNewTest = init
    .then(mint(2, 3)).then(send(List((0, 1, 2)))).expect(reply == Sent(true))
    .then(pin((0, 1, 2), 2)).expect(reply == Pinned(0))
    .then(otherReceives(0)).expect(reply == OtherReceived(true) and allInvariants)
    .then(otherSends(1)).then(receive(0)).expect(reply == Received(List((1, 1, 2))))
    .then(route(0)).then(drainReleased).expect(releases == Map(1 -> 0) and liveCount == 1)
    .then(held((1, 1, 2), 2)).expect(reply == Resolved(3) and opened.get(2) == 1 and allInvariants)

  run duplicateOrRefusedMovesNothingTest = init
    .then(mint(2, 1)).then(mint(2, 2))
    .then(send(List((0, 1, 2), (0, 1, 2)))).expect(reply == Sent(false))
    .then(pin((1, 1, 2), 2)).then(send(List((0, 1, 2), (1, 1, 2)))).expect(reply == Sent(false))
    .then(unpin(1)).then(send(List((1, 1, 2)))).expect(reply == Sent(true))
    .then(send(List((0, 1, 2), (1, 1, 2)))).expect(reply == Sent(false) and sent.length() == 1)
    .then(held((0, 1, 2), 2)).expect(reply == Resolved(1) and allInvariants)

  run cancelledWhileQueuedDestroysTest = init
    .then(mint(2, 1)).then(send(List((0, 1, 2))))
    .then(dropMessage(0)).expect(releases == Map(1 -> 1) and opened.get(2) == 0)
    .then(route(0)).then(drainReleased).expect(releases == Map(1 -> 1) and liveCount == 0 and allInvariants)

  // This table is the job's.
  run stopAfterTakeClosesOnceTest = init
    .then(otherMints(2)).then(otherSends(1)).then(receive(0)).expect(reply == Received(List((0, 1, 2))))
    .then(discard).expect(releases == Map(1 -> 1) and opened.get(2) == 0)
    .then(drainReleased).expect(releases == Map(1 -> 1) and allInvariants)

  // Roc drops the box before the host reads the message that names it.
  run pageDropWhileRequestInFlightTest = init
    .then(mint(2, 1)).then(route(0))
    .then(send(List((0, 1, 2)))).expect(reply == Sent(true))
    .then(drainReleased).expect(reply == Drained(List((0, 1, 2))) and releases == Map(1 -> 0))
    .then(mint(2, 2)).expect(reply == Minted(0))
    .then(receive(0)).expect(reply == Received(List((1, 1, 2))) and allInvariants)

  // A message that finds no room stays whole, and closes when it is dropped.
  run noRoomTakesNothingTest = init
    .then(mint(2, 1)).then(otherMints(2)).then(otherMints(2)).then(otherSends(2))
    .then(receive(0)).expect(reply == Received(List()) and liveCount == 1 and sent.length() == 1)
    .then(dropMessage(0)).expect(releases == Map(1 -> 0, 2 -> 1, 3 -> 1) and allInvariants)
}
