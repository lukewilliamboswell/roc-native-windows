// A TCP connection of a job, in host/crates/host-net and
// host/src/effects/tcp/mod.rs.

module tcp_state {
  type Native = {
    kept: int, held: int, searched: int, receiving: bool, sending: int,
    drained: bool, failed: bool, closed: bool, unsent: bool
  }
  type Look = { now: Native, said: str, count: int, looked: int }

  pure val fresh: Native = { kept: 0, held: 0, searched: 0, receiving: false, sending: 0, drained: false, failed: false, closed: false, unsent: false }
  pure def says(n: Native, said: str): Look = { now: n, said: said, count: 0, looked: 0 }
  pure def least(a: int, b: int): int = if (a < b) a else b

  pure def waitLook(n: Native): Look =
    if (n.receiving) says(n, "waits")
    else if (n.drained) says(n, if (n.failed) "failed" else "closed")
    else says({ ...n, receiving: true }, "receives")

  pure def readLook(n: Native, most: int): Look =
    if (n.closed) says(n, "closed")
    else if (n.held > 0)
      val count = least(n.held, most)
      { ...says({ ...n, held: n.held - count, searched: if (n.searched > count) n.searched - count else 0 }, "bytes"), count: count }
    else if (n.kept > 0)
      val count = least(n.kept, most)
      { ...says({ ...n, kept: n.kept - count }, "bytes"), count: count }
    else waitLook(n)

  pure def lineLook(n: Native, line: int, end: int): Look =
    val whole = { ...n, held: n.held + n.kept, kept: 0 }
    val reach = least(whole.held, line + 1)
    val none = { ...whole, searched: reach }
    if (n.closed) says(n, "closed")
    else if (end > whole.searched and end <= reach)
      { now: { ...whole, held: whole.held - end, searched: 0 }, said: "line", count: end, looked: end - whole.searched }
    else
      val look =
        if (whole.held > line) says(none, "too large")
        else if (whole.held > 0 and whole.drained and not(whole.failed) and not(whole.receiving))
          { ...says({ ...none, held: 0, searched: 0 }, "last"), count: whole.held }
        else waitLook(none)
      { ...look, looked: reach - whole.searched }

  pure def writeLook(n: Native, piece: int, left: int): Look =
    if (n.closed) says(n, "closed")
    else if (n.failed and (left > 0 or n.sending > 0 or n.unsent)) says(n, "failed")
    else if (n.sending > 0) says(n, "waits")
    else if (left == 0) says(n, "sent")
    else { ...says({ ...n, sending: least(left, piece) }, "sends"), count: least(left, piece) }

  pure def receive(n: Native, count: int, last: bool, fails: bool): Native =
    val done = { ...n, receiving: false }
    if (n.closed) done else { ...done, kept: count, drained: n.drained or last or count == 0, failed: n.failed or fails }
  pure def send(n: Native, fails: bool): Native =
    { ...n, sending: 0, failed: n.failed or (fails and not(n.closed)), unsent: n.unsent or (fails and not(n.closed)) }
  pure def shut(n: Native): Native = { ...n, closed: true, kept: 0, held: 0, searched: 0 }
}

// Supports both macOS detailed step traces and Windows M1 `tcp/mod.rs` direct
// operation emissions (`received [len, 0, 0]`, `lines [len]`, `sent [len]`,
// `fails []`, `close []`).
module tcp_connection_rules {
  import tcp_state.*
  const PIECE: int
  const LINE: int
  var native: Native

  pure def bit(isSet: bool): int = if (isSet) 1 else 0
  pure def encode(n: Native): List[int] =
    List(PIECE, LINE, n.kept, n.held, n.searched, bit(n.receiving), n.sending, bit(n.drained), bit(n.failed), bit(n.closed), bit(n.unsent))
  action restore(data) = all {
    data[0] == PIECE, data[1] == LINE,
    native' = { kept: data[2], held: data[3], searched: data[4], receiving: data[5] == 1, sending: data[6],
      drained: data[7] == 1, failed: data[8] == 1, closed: data[9] == 1, unsent: data[10] == 1 },
  }
  def matches(data) = encode(native) == data
  pure def sound(n: Native): bool = and {
    n.kept <= PIECE, n.sending <= PIECE, n.held <= LINE + PIECE, n.searched <= n.held,
    n.receiving implies n.kept == 0,
  }

  pure def is(look: Look, code: int, first: str, second: str): bool =
    look.said == (if (code == 0) first else if (code == 1) second else if (code == 2) "waits"
      else if (code == 3) "closed" else if (code == 4) "failed" else if (code == 5) "too large" else "unknown")

  action capture_read(args) = {
    val look = readLook(native, args[0])
    all { args[0] > 0, is(look, args[1], "bytes", "receives"), look.count == args[2], native' = look.now }
  }
  action capture_lines(args) = all {
    not(native.closed), args.length() == 1,
    if (native.held + native.kept > 0) all {
      args[0] > 0 and args[0] <= native.held + native.kept,
      native' = { ...native, held: native.held + native.kept - args[0], kept: 0, searched: 0 },
    } else all {
      args[0] >= 0 and args[0] <= LINE,
      native' = native,
    },
  }
  action capture_line(args) = {
    val look = lineLook(native, LINE, 0)
    all { is(look, args[0], "last", "receives"), native' = look.now }
  }
  action capture_write(args) = {
    val look = writeLook(native, PIECE, args[0])
    all { is(look, args[1], "sent", "sends"), look.count == args[2], native' = look.now }
  }
  action capture_received(args) = all {
    args.length() == 3,
    0 <= args[1] and args[1] <= 1 and 0 <= args[2] and args[2] <= 1,
    if (native.receiving) all {
      args[0] >= 0, args[0] <= PIECE, args[0] > 0 or args[1] == 1 or args[2] == 1 or native.closed,
      native' = receive(native, args[0], args[1] == 1, args[2] == 1),
    } else all {
      not(native.closed),
      args[0] >= 0 and args[0] <= LINE,
      native' = { ...native, drained: native.drained or args[1] == 1, failed: native.failed or args[2] == 1 },
    },
  }
  action capture_sent(args) = all {
    args.length() == 1,
    if (native.sending > 0) native' = send(native, args[0] == 1)
    else all { not(native.closed), args[0] >= 0, native' = native },
  }
  action capture_fails(args) = all { args == List(), native' = { ...native, failed: true } }
  action capture_stalls(args) = all { args == List(), native' = { ...native, failed: true } }
  action capture_close(args) = all { args == List(), not(native.closed), native' = shut(native) }
  action checkpoint = all { sound(native), native' = native }
}

module tcp_connection {
  import tcp_state.*
  import tcp_connection_rules(PIECE = 65536, LINE = 1048576) as recorded

  type State = {
    n: Native,
    came: int, read: int, breaks: Set[int],
    gone: int, left: int,
    wants: int,
    readable: bool, writable: bool,
    reads: int, receives: int, cancels: int,
    looked: int, more: int,
    readSaid: str, writeSaid: str
  }
  var state: State
  pure val piece = 3
  pure val line = 5
  pure val most = 12

  pure def looks(s: State, wanted: int, goesOn: bool): State =
    val ends = s.breaks.filter(at => at >= s.read).map(at => at - s.read + 1)
    val end = ends.fold(0, (first, at) => if (first == 0 or at < first) at else first)
    val look = if (wanted < 0) lineLook(s.n, line, end) else readLook(s.n, wanted)
    val begins = look.said == "receives"
    { ...s, n: look.now, read: s.read + look.count, looked: s.looked + look.looked,
      wants: if (begins or look.said == "waits") wanted else 0, readSaid: look.said,
      receives: s.receives + (if (begins) 1 else 0), more: s.more + (if (begins and goesOn and wanted < 0) 1 else 0) }

  pure def shuts(s: State): State =
    if (s.n.closed) s else { ...s, n: shut(s.n), cancels: s.cancels + 1, readable: true, writable: true }

  pure def looksToWrite(s: State, left: int): State =
    val look = writeLook(s.n, piece, left)
    val waits = look.said == "sends" or look.said == "waits"
    val said = { ...s, n: look.now, left: if (waits) left - look.count else -1, writeSaid: look.said }
    if (look.said == "failed") shuts(said) else said

  action init = state' = {
    n: fresh, came: 0, read: 0, breaks: Set(), gone: 0, left: -1, wants: 0, readable: false, writable: false,
    reads: 0, receives: 0, cancels: 0, looked: 0, more: 0, readSaid: "", writeSaid: ""
  }

  action startRead(count) = all { state.wants == 0, state' = looks({ ...state, reads: state.reads + 1 }, count, false) }
  action startLine = all { state.wants == 0, state' = looks({ ...state, reads: state.reads + 1 }, -1, false) }
  action lookToRead = all { state.wants != 0, state.readable, state' = looks({ ...state, readable: false }, state.wants, true) }
  action readTimesOut = all { state.wants != 0, state' = { ...state, wants: 0, readSaid: "timed out" } }

  action startWrite(count) = all { state.left < 0, state' = looksToWrite(state, count) }
  action lookToWrite = all { state.left >= 0, state.writable, state' = looksToWrite({ ...state, writable: false }, state.left) }
  action writeTimesOut = all { state.left >= 0, state' = shuts({ ...state, left: -1, writeSaid: "timed out" }) }

  action received(count, ends, last, fails) = all {
    state.n.receiving, count > 0 or last or fails, state.came + count <= most,
    val done = { ...state, n: receive(state.n, count, last, fails), readable: true }
    state' = if (state.n.closed) done
      else { ...done, came: state.came + count, breaks: state.breaks.union(ends.filter(at => at < count).map(at => state.came + at)) },
  }

  action sent(fails) = all {
    state.n.sending > 0,
    state' = { ...state, n: send(state.n, fails), writable: true, readable: state.readable or fails,
      gone: if (fails) state.gone else state.gone + state.n.sending },
  }

  action fails = all { not(state.n.failed), not(state.n.closed),
    state' = { ...state, n: { ...state.n, failed: true }, readable: true, writable: true } }

  action close = all { not(state.n.closed), state' = shuts(state) }

  action step = {
    nondet count = 1.to(4).oneOf()
    nondet amount = 0.to(7).oneOf()
    nondet ends = Set(Set(), Set(0), Set(1), Set(2), Set(0, 1), Set(0, 2)).oneOf()
    nondet last = Set(false, true).oneOf()
    nondet broken = Set(false, true).oneOf()
    val late = state.came + state.gone >= 6
    any {
      startRead(count), startLine, lookToRead, readTimesOut,
      startWrite(amount), lookToWrite,
      all { late, writeTimesOut },
      all { count <= piece, late or not(last or broken), received(count, ends, last, broken) },
      all { late, received(0, Set(), last, broken) },
      all { late or not(broken), sent(broken) },
      all { late, fails },
      all { late, close },
    }
  }

  val invEachByteOnce = and {
    state.read <= state.came,
    not(state.n.closed) implies state.read + state.n.held + state.n.kept == state.came
  }
  val invWholeLines = and {
    state.readSaid == "line" implies state.breaks.contains(state.read - 1),
    state.readSaid == "last" implies state.n.drained and state.read == state.came
  }
  val invHoldsOneLine = and {
    state.n.held <= line + piece,
    state.wants < 0 implies state.n.held <= line and state.n.searched == state.n.held
  }
  val invSearchedOnce = state.looked <= state.came
  val invHoldsOneReceive = state.n.kept <= piece and (state.n.receiving implies state.n.kept == 0)
  val invFailureComesLast = state.readSaid == "failed" implies state.n.drained and not(state.n.receiving)
  val invReceivesOnDemand = state.receives <= state.reads + state.more
  val invWaitsForSomething = and {
    state.wants != 0 implies state.n.receiving or state.readable,
    state.left >= 0 implies state.n.sending > 0 or state.writable
  }
  val invNothingUnheard = and {
    state.wants != 0 and (state.n.kept > 0 or state.n.closed or state.n.drained and not(state.n.receiving)) implies state.readable,
    state.left >= 0 and (state.n.sending == 0 or state.n.closed) implies state.writable
  }
  val invCancelledOnce = state.cancels == (if (state.n.closed) 1 else 0)
  val invSentWhole = state.writeSaid == "sent" and state.left < 0 implies state.n.sending == 0 or state.n.closed
  val invRefusedPieceFails = state.writeSaid == "sent" implies not(state.n.unsent)
  val allInvariants = and {
    invEachByteOnce, invWholeLines, invHoldsOneLine, invSearchedOnce, invHoldsOneReceive, invFailureComesLast,
    invReceivesOnDemand, invWaitsForSomething, invNothingUnheard, invCancelledOnce, invSentWhole, invRefusedPieceFails
  }

  run aShortReadLeavesTheRestTest = init.then(startRead(1)).then(received(3, Set(), false, false)).then(lookToRead)
    .expect(state.read == 1 and state.n.kept == 2 and allInvariants)
    .then(startRead(4)).expect(state.read == 3 and state.receives == 1 and allInvariants)
  run aReadThatTimedOutLosesNothingTest = init.then(startRead(4)).then(readTimesOut).then(received(2, Set(), false, false))
    .then(startRead(4)).expect(state.read == 2 and state.receives == 1 and allInvariants)
  run theLastBytesComeBeforeTheEndTest = init.then(startRead(4)).then(received(2, Set(), true, true)).then(lookToRead)
    .expect(state.readSaid == "bytes").then(startRead(4)).expect(state.readSaid == "failed" and allInvariants)
  run aFailureWaitsForTheReceiveTest = init.then(startRead(4)).then(fails).then(lookToRead)
    .expect(state.readSaid == "waits" and state.wants == 4 and allInvariants)
    .then(received(2, Set(), false, false)).then(lookToRead).expect(state.readSaid == "bytes" and state.read == 2 and allInvariants)
    .then(startRead(4)).then(received(0, Set(), true, true)).then(lookToRead).expect(state.readSaid == "failed" and allInvariants)
  run bytesBehindAFailureTest = init.then(startWrite(1)).then(fails).then(startRead(4)).expect(state.readSaid == "receives")
    .then(received(3, Set(), false, true)).then(lookToRead).then(startRead(4)).expect(state.readSaid == "receives")
    .then(received(1, Set(), false, true)).then(lookToRead).then(startRead(4)).then(received(0, Set(), true, true)).then(lookToRead)
    .expect(state.readSaid == "failed" and state.read == 4 and allInvariants)
  run aPeerThatEndedCanStillReadTest = init.then(startRead(1)).then(received(0, Set(), true, false)).then(lookToRead)
    .expect(state.readSaid == "closed").then(startWrite(4)).then(sent(false)).then(lookToWrite).then(sent(false)).then(lookToWrite)
    .expect(state.writeSaid == "sent" and state.gone == 4 and allInvariants)
  run aResetAfterTheWriteTest = init.then(startWrite(2)).then(sent(false)).then(fails).then(lookToWrite)
    .expect(state.writeSaid == "sent" and state.gone == 2 and not(state.n.closed))
    .then(startRead(4)).then(received(3, Set(), false, true)).then(lookToRead).expect(state.read == 3 and allInvariants)
  run aPieceThatIsNotSentTest = init.then(startWrite(2)).then(sent(true)).then(lookToWrite)
    .expect(state.writeSaid == "failed" and state.gone == 0 and state.n.closed and allInvariants)
  run aFailedWriteEndsTheReadTest = init.then(startRead(1)).then(startWrite(5)).then(writeTimesOut).then(lookToRead)
    .expect(state.readSaid == "closed" and state.cancels == 1 and allInvariants)
    .then(received(3, Set(), false, false)).then(startRead(1)).expect(state.readSaid == "closed" and state.read == 0 and allInvariants)

  run aLineAcrossATimeoutTest = init.then(startLine).then(received(3, Set(0, 1), false, false)).then(lookToRead)
    .expect(state.readSaid == "line" and state.read == 1).then(startLine).expect(state.read == 2 and state.receives == 1)
    .then(startLine).expect(state.n.held == 1 and state.n.receiving and allInvariants).then(readTimesOut)
    .then(received(2, Set(1), false, false)).then(startLine)
    .expect(state.readSaid == "line" and state.read == 5 and state.looked == 5 and allInvariants)
  run aLineOfTheLimitTest = init.then(startLine).then(received(3, Set(), false, false)).then(lookToRead)
    .then(received(3, Set(2), false, false)).then(lookToRead)
    .expect(state.readSaid == "line" and state.read == 6 and allInvariants)
    .then(startLine).then(received(3, Set(), false, false)).then(lookToRead)
    .then(received(3, Set(), false, false)).then(lookToRead)
    .expect(state.readSaid == "too large" and state.n.held == 6 and allInvariants)
    .then(startLine).expect(state.readSaid == "too large" and state.looked == 12)
    .then(startRead(4)).expect(state.read == 10 and allInvariants)
  run aLastLineNeedsNoEndTest = init.then(startLine).then(received(2, Set(), true, false)).then(lookToRead)
    .expect(state.readSaid == "last" and state.read == 2 and allInvariants).then(startLine).expect(state.readSaid == "closed")
  run aFailureCutsTheLastLineTest = init.then(startLine).then(received(2, Set(), true, true)).then(lookToRead)
    .expect(state.readSaid == "failed" and state.read == 0).then(startRead(4)).expect(state.read == 2 and allInvariants)

  run captureTest = recorded::restore(List(65536, 1048576, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    .then(recorded::capture_write(List(6, 1, 6))).then(recorded::capture_sent(List(0))).then(recorded::capture_write(List(0, 0, 0)))
    .then(recorded::capture_line(List(1))).then(recorded::capture_received(List(40, 0, 0)))
    .then(recorded::capture_lines(List(30))).then(recorded::capture_line(List(1)))
    .expect(recorded::matches(List(65536, 1048576, 0, 10, 10, 1, 0, 0, 0, 0, 0)))
    .then(recorded::capture_fails(List())).then(recorded::capture_line(List(2)))
    .then(recorded::capture_received(List(5, 1, 0))).then(recorded::capture_line(List(4)))
    .then(recorded::capture_read(List(100, 0, 15))).then(recorded::capture_read(List(100, 4, 0)))
    .then(recorded::capture_close(List())).then(recorded::checkpoint)

  run windowsCaptureTest = recorded::restore(List(65536, 1048576, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    .then(recorded::capture_sent(List(12)))
    .then(recorded::capture_received(List(40, 0, 0)))
    .then(recorded::capture_lines(List(18)))
    .then(recorded::capture_fails(List()))
    .then(recorded::capture_close(List()))
    .then(recorded::checkpoint)
}
