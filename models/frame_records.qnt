// The callback threads post delivery. Only a main-actor action can write a
// frame row. Posting and delivery can still occur after the row is final.
module frame_records_machine {
  const FRAMES: int
  const SURFACES: int

  type Row = { presentedTime: bool, gpuTime: bool, skipped: bool }
  type Flight = {
    surface: int, skipped: bool,
    presentedPosted: bool, gpuPosted: bool,
    presentedDelivered: bool, gpuDelivered: bool,
    hasPresented: bool, hasGPU: bool, presentedTime: bool,
    rows: List[Row],
  }

  var state: List[Flight]
  var retired: Set[int]
  var stopped: bool

  pure val empty: Flight = {
    surface: 0, skipped: false,
    presentedPosted: false, gpuPosted: false,
    presentedDelivered: false, gpuDelivered: false,
    hasPresented: false, hasGPU: false, presentedTime: false,
    rows: List(),
  }
  val ids = 1.to(FRAMES)
  val surfaces = 1.to(SURFACES)
  action init = all {
    state' = 0.range(FRAMES).foldl(List(), (slots, _) => slots.append(empty)),
    retired' = Set(),
    stopped' = false,
  }

  def flight(id: int): Flight = state[id - 1]
  pure def pending(f: Flight): bool = f.surface != 0 and f.rows.length() == 0
  pure def row(f: Flight): Row = {
    presentedTime: f.presentedTime, gpuTime: f.hasGPU, skipped: f.skipped,
  }
  pure def write(f: Flight): Flight = { ...f, rows: f.rows.append(row(f)) }
  pure def complete(f: Flight): Flight =
    if (f.hasPresented and f.hasGPU) write(f) else f

  action update(id, f) = all {
    state' = state.replaceAt(id - 1, f),
    retired' = retired,
    stopped' = stopped,
  }

  action begin(id, surface, skipped) = {
    val f: Flight = { ...empty, surface: surface, skipped: skipped }
    all {
      flight(id).surface == 0 and not(stopped) and not(retired.contains(surface)),
      surfaces.contains(surface),
      update(id, if (skipped) write(f) else f),
    }
  }
  action frame(id, surface) = begin(id, surface, false)
  action skippedFrame(id, surface) = begin(id, surface, true)

  action noDrawable(id) = {
    val f = flight(id)
    all {
      pending(f) and not(f.hasPresented or f.presentedPosted or f.gpuPosted),
      update(id, { ...f, hasPresented: true }),
    }
  }
  action presentedPosted(id) = {
    val f = flight(id)
    all {
      f.surface != 0 and not(f.skipped or f.presentedPosted or f.hasPresented),
      update(id, { ...f, presentedPosted: true }),
    }
  }
  action gpuPosted(id) = {
    val f = flight(id)
    all {
      f.surface != 0 and not(f.skipped or f.gpuPosted),
      update(id, { ...f, gpuPosted: true }),
    }
  }
  action presented(id) = {
    val f = flight(id)
    val delivered: Flight = { ...f, presentedDelivered: true }
    all {
      f.presentedPosted and not(f.presentedDelivered),
      update(id, if (pending(f))
        complete({ ...delivered, hasPresented: true, presentedTime: true })
        else delivered),
    }
  }
  action gpu(id) = {
    val f = flight(id)
    val delivered: Flight = { ...f, gpuDelivered: true }
    all {
      f.gpuPosted and not(f.gpuDelivered),
      update(id, if (pending(f)) complete({ ...delivered, hasGPU: true }) else delivered),
    }
  }

  action retire(surface) = all {
    surfaces.contains(surface) and not(stopped or retired.contains(surface)),
    state' = state.foldl(List(), (slots, f) => slots.append(
      if (f.surface == surface and pending(f)) write(f) else f)),
    retired' = retired.union(Set(surface)),
    stopped' = stopped,
  }
  action stop = all {
    not(stopped),
    state' = state.foldl(List(), (slots, f) => slots.append(if (pending(f)) write(f) else f)),
    retired' = retired,
    stopped' = true,
  }

  action step = any {
    nondet id = ids.oneOf()
    nondet surface = surfaces.oneOf()
    frame(id, surface),
    nondet id = ids.oneOf()
    nondet surface = surfaces.oneOf()
    skippedFrame(id, surface),
    nondet id = ids.oneOf()
    noDrawable(id),
    nondet id = ids.oneOf()
    presentedPosted(id),
    nondet id = ids.oneOf()
    gpuPosted(id),
    nondet id = ids.oneOf()
    presented(id),
    nondet id = ids.oneOf()
    gpu(id),
    nondet surface = surfaces.oneOf()
    retire(surface),
    stop,
  }

  val allInvariants = state.foldl(true, (valid, f) => valid and and {
    f.surface == 0 implies f == empty,
    f.rows.length() <= 1,
    f.rows.length() == 1 implies f.rows == List(row(f)),
    (f.surface != 0 and (f.skipped or (f.hasPresented and f.hasGPU) or
      retired.contains(f.surface) or stopped)) == (f.rows.length() == 1),
    f.presentedDelivered implies f.presentedPosted,
    f.gpuDelivered implies f.gpuPosted,
    f.presentedTime == (f.hasPresented and f.presentedPosted),
    f.presentedTime implies f.presentedDelivered,
    f.hasGPU implies f.gpuDelivered,
    f.skipped implies not(f.hasPresented or f.hasGPU or f.presentedPosted or f.gpuPosted),
  })
}

// Each capture instance represents one frame. Retire and stop log their
// effect on each pending frame. Timestamps aren't in the transition arguments.
module frame_records_rules {
  const FRAMES: int
  import frame_records_machine(FRAMES = FRAMES, SURFACES = 1) as records
  var origin: List[int]

  action restore(data) = all {
    FRAMES == 1 and data.length() == 3 and data[0] == FRAMES,
    data[1] > 0 and data[2] > 0,
    origin' = data,
    records::init,
  }
  def complete = records::allInvariants and records::flight(1).rows.length() == 1
  def matches(data) = origin == data and complete
  def argsMatch(args) = args == origin.slice(1, 3)
  action same = origin' = origin

  action capture_frame(args) = all { argsMatch(args), records::frame(1, 1), same }
  action capture_skippedFrame(args) = all { argsMatch(args), records::skippedFrame(1, 1), same }
  action capture_noDrawable(args) = all { argsMatch(args), records::noDrawable(1), same }
  action capture_presentedPosted(args) = all { argsMatch(args), records::presentedPosted(1), same }
  action capture_gpuPosted(args) = all { argsMatch(args), records::gpuPosted(1), same }
  action capture_presented(args) = all { argsMatch(args), records::presented(1), same }
  action capture_gpu(args) = all { argsMatch(args), records::gpu(1), same }
  action capture_retire(args) = all {
    argsMatch(args) and records::pending(records::flight(1)), records::retire(1), same,
  }
  action capture_stop(args) = all {
    argsMatch(args) and records::pending(records::flight(1)), records::stop, same,
  }
  action checkpoint = all {
    complete,
    records::state' = records::state,
    records::retired' = records::retired,
    records::stopped' = records::stopped,
    same,
  }
}

module frame_records {
  import frame_records_machine(FRAMES = 3, SURFACES = 2).*

  run gpuBeforePresentedTest = init
    .then(frame(1, 1)).then(gpuPosted(1)).then(gpu(1))
    .expect(pending(flight(1)))
    .then(presentedPosted(1)).then(presented(1))
    .expect(flight(1).rows == List({ presentedTime: true, gpuTime: true, skipped: false }) and allInvariants)

  run reloadWithFramesInFlightTest = init
    .then(frame(1, 1)).then(frame(2, 1)).then(presentedPosted(2)).then(presented(2))
    .then(frame(3, 2)).then(retire(1))
    .then(gpuPosted(2)).then(gpu(2))
    .expect(flight(1).rows == List({ presentedTime: false, gpuTime: false, skipped: false }) and
      flight(2).rows == List({ presentedTime: true, gpuTime: false, skipped: false }) and
      pending(flight(3)) and allInvariants)

  run stopWithFramesInFlightTest = init
    .then(frame(1, 1)).then(gpuPosted(1)).then(gpu(1))
    .then(frame(2, 2)).then(stop)
    .then(presentedPosted(1)).then(presented(1))
    .expect(flight(1).rows == List({ presentedTime: false, gpuTime: true, skipped: false }) and
      flight(2).rows == List({ presentedTime: false, gpuTime: false, skipped: false }) and allInvariants)

  run offscreenAndSkippedTest = init
    .then(frame(1, 1)).then(noDrawable(1)).then(gpuPosted(1)).then(gpu(1))
    .then(skippedFrame(2, 1))
    .expect(flight(1).rows == List({ presentedTime: false, gpuTime: true, skipped: false }) and
      flight(2).rows == List({ presentedTime: false, gpuTime: false, skipped: true }) and allInvariants)
}
