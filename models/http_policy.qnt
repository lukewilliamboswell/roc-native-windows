// -*- mode: Bluespec; -*-

/**
 * Formal state-machine specification of the Windows host HTTP grant
 * policy, redirect allowlist enforcement, header/body/redirect ceilings,
 * WinHTTP handle lifetime under `Stop::cancel`, and streaming progress /
 * terminal delivery ordering in:
 * - `host/crates/host-policy/src/http.rs` (`Policy`, `Origin`, `Target`)
 * - `host/src/effects/http.rs` (`Request`, `Handle`, `Guarded`, `redirect_target`, `response_headers`)
 * - `host/src/effects.rs` (`Effects::start`, `Effects::cancel`, `Effects::poll`, `Stop`)
 *
 * Scope & Fidelity Notes:
 * - Bounded small domains (`REQ_IDS = {1, 2, 3}`, 5 distinct `(scheme, host, port)`
 *   origins covering allowed, cross-origin allowed, scheme-downgrade, port-mismatch,
 *   and disallowed third-party targets, `MAX_REDIRECTS = 2`, `MAX_REQ_HEADER_COUNT = 3`,
 *   `MAX_REQ_HEADER_BYTES = 4`, `MAX_RESP_HEADER_BYTES = 4`, `MAX_BODY_BYTES = 4`)
 *   keep simulation fast while exercising every policy, redirect, ceiling, handle-race,
 *   and streaming interleaving.
 * - Models the full WinHTTP handle hierarchy (`session -> connection -> request`)
 *   per request and per redirect hop, instrumenting double-close, use-after-close,
 *   parent-before-child close, and handle leaks across normal completion, denial,
 *   ceiling failure, timeout, and asynchronous `Stop::cancel`.
 */
module http_policy {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// Mirrors `MAX_REDIRECTS: usize = 20` (`host/src/effects/http.rs`).
  pure val MAX_REDIRECTS: int = 2

  /// Mirrors `MAX_HEADERS: usize = 256 << 10` (`host/src/effects/http.rs`)
  /// applied to both request headers (`Request::target`) and response headers
  /// (`response_headers`).
  pure val MAX_REQ_HEADER_BYTES: int = 4
  pure val MAX_RESP_HEADER_BYTES: int = 4

  /// Bounded request header count ceiling explored alongside byte size.
  pure val MAX_REQ_HEADER_COUNT: int = 3

  /// Mirrors `MAX_BODY: usize = 16 << 20` (`host/src/effects/http.rs`).
  pure val MAX_BODY_BYTES: int = 4

  /// Sentinel for an absent WinHTTP handle (`0` = no handle).
  pure val NO_HANDLE: int = 0

  /// Bounded concurrent HTTP ask identifiers (`u32` ask ids in `Effects`).
  pure val REQ_IDS: Set[int] = Set(1, 2, 3)

  /// Chunk sizes returned by `WinHttpReadData`.
  pure val CHUNK_SIZES: Set[int] = Set(1, 2, 3)

  /// Response header sizes below, at, and above `MAX_RESP_HEADER_BYTES`.
  pure val RESP_HEADER_SIZES: Set[int] = Set(2, 4, 5)

  /// URL scheme (`Origin.secure` in `host/crates/host-policy/src/http.rs`).
  type Scheme =
    | Https
    | Http

  /// Normalized ASCII DNS host (`Origin.host` in `host/crates/host-policy/src/http.rs`).
  type Host =
    | HostApi
    | HostOther
    | HostEvil

  /// Exact HTTP origin tuple (`struct Origin`, `host/crates/host-policy/src/http.rs`).
  type Origin = {
    scheme: Scheme,
    host: Host,
    port: int,
  }

  /// Canonical allowed primary origin (`https://api.example:443`).
  pure val ORIGIN_API_HTTPS: Origin = { scheme: Https, host: HostApi, port: 443 }

  /// Scheme-downgrade variant of primary host (`http://api.example:80`).
  pure val ORIGIN_API_HTTP: Origin = { scheme: Http, host: HostApi, port: 80 }

  /// Port-mismatch variant of primary host (`https://api.example:8443`).
  pure val ORIGIN_API_ALT_PORT: Origin = { scheme: Https, host: HostApi, port: 8443 }

  /// Second granted origin (`https://other.example:443`) for cross-origin
  /// allowed redirect checks (must not auto-follow or leak credentials).
  pure val ORIGIN_OTHER_HTTPS: Origin = { scheme: Https, host: HostOther, port: 443 }

  /// Disallowed third-party origin (`https://evil.example:443`).
  pure val ORIGIN_EVIL_HTTPS: Origin = { scheme: Https, host: HostEvil, port: 443 }

  pure val ALL_ORIGINS: Set[Origin] = Set(
    ORIGIN_API_HTTPS,
    ORIGIN_API_HTTP,
    ORIGIN_API_ALT_PORT,
    ORIGIN_OTHER_HTTPS,
    ORIGIN_EVIL_HTTPS
  )

  /// The granted origins (`Policy(Arc<BTreeSet<Origin>>)`,
  /// `host/crates/host-policy/src/http.rs`), from the app's
  /// `Win.Features.http({ origins })`. The startup pass validates them and
  /// seals them before `Effects::new` (`host/src/grants.rs`), and nothing
  /// changes them afterwards, so the model holds them as a constant.
  pure val ALLOWED_ORIGINS: Set[Origin] = Set(
    ORIGIN_API_HTTPS,
    ORIGIN_OTHER_HTTPS
  )

  /// Initial URL passed to `Target::parse` (`host/crates/host-policy/src/http.rs`).
  type InputUrl =
    | UrlValid(Origin)
    | UrlMalformed

  /// Request method and header block validated by `Request::target`
  /// (`host/src/effects/http.rs`).
  type HeaderInput =
    | HeadersValid({ count: int, bytes: int, hasCredentials: bool })
    | HeadersInvalidOrRestricted

  /// Redirect `Location` header resolved by `redirect_target` (`UrlCombineW`
  /// + `Target::parse`, `host/src/effects/http.rs`).
  type RedirectLocation =
    | LocNone
    | LocTarget(Origin)
    | LocMalformed

  /// WinHTTP native handle kind (`session -> connection -> request`).
  type HandleKind =
    | HSession
    | HConnection
    | HRequest

  /// Per-handle lifecycle record tracking open/close discipline and races.
  type HandleRecord = {
    reqId: int,
    kind: HandleKind,
    hop: int,
    isOpen: bool,
    closeCount: int,
    useAfterClose: bool,
    closedWhileChildOpen: bool,
  }

  /// Execution phase of an HTTP request worker (`Effects::start` + `Request::fetch`
  /// + `Request::hop`).
  type WorkerPhase =
    | WIdle
    | WPreFlightDone
    | WSpawned
    | WSessionOpen
    | WConnecting
    | WSent
    | WStreaming
    | WFinished

  /// Terminal outcome encoded into a service answer (`host/src/effects/http.rs`).
  type TerminalKind =
    | TermSuccess({ status: int, bodyBytes: int })
    | TermPolicyDenied
    | TermError
    | TermTimeout

  /// Completion channel item (`enum Outcome`, `host/src/effects.rs`).
  type MsgKind =
    | MsgProgress(int)
    | MsgTerminal(TerminalKind)

  /// Entry buffered in `Effects.completed: mpsc::Receiver<Completion>`.
  type CompletedMsg = {
    reqId: int,
    generation: int,
    kind: MsgKind,
  }

  /// Ghost record of a network transmission emitted by `WinHttpSendRequest`.
  type NetworkTx = {
    reqId: int,
    origin: Origin,
    initialOrigin: Origin,
    sentCredentials: bool,
    hop: int,
  }

  /// Per-request worker and security metadata.
  type ReqState = {
    phase: WorkerPhase,
    generation: int,
    initialOrigin: Origin,
    currentOrigin: Origin,
    hasCredentials: bool,
    hasProgress: bool,
    redirects: int,
    responseStatus: int,
    streamedBytes: int,
    sessionHandle: int,
    connHandle: int,
    reqHandle: int,
    deniedByPolicy: bool,
    malformedInput: bool,
    exceededCeiling: bool,
  }

  /// Explored valid request header inputs within ceilings.
  pure val VALID_HEADER_INPUTS: Set[HeaderInput] = Set(
    HeadersValid({ count: 1, bytes: 2, hasCredentials: false }),
    HeadersValid({ count: 2, bytes: 4, hasCredentials: true })
  )

  /// Explored invalid, restricted, or oversized request header inputs.
  pure val BAD_HEADER_INPUTS: Set[HeaderInput] = Set(
    HeadersValid({ count: 4, bytes: 2, hasCredentials: false }),
    HeadersValid({ count: 2, bytes: 5, hasCredentials: true }),
    HeadersInvalidOrRestricted
  )

  /// Explored initial URL inputs (allowed, disallowed, and malformed).
  pure val URL_INPUTS: Set[InputUrl] = Set(
    UrlValid(ORIGIN_API_HTTPS),
    UrlValid(ORIGIN_API_HTTP),
    UrlValid(ORIGIN_API_ALT_PORT),
    UrlValid(ORIGIN_OTHER_HTTPS),
    UrlValid(ORIGIN_EVIL_HTTPS),
    UrlMalformed
  )

  /// Explored request header inputs (valid within/above ceilings, with/without
  /// credentials, and invalid/restricted headers or method).
  pure val HEADER_INPUTS: Set[HeaderInput] =
    VALID_HEADER_INPUTS.union(BAD_HEADER_INPUTS)

  /// Explored redirect `Location` outcomes on each hop.
  pure val REDIRECT_LOCATIONS: Set[RedirectLocation] = Set(
    LocNone,
    LocTarget(ORIGIN_API_HTTPS),
    LocTarget(ORIGIN_API_HTTP),
    LocTarget(ORIGIN_API_ALT_PORT),
    LocTarget(ORIGIN_OTHER_HTTPS),
    LocTarget(ORIGIN_EVIL_HTTPS),
    LocMalformed
  )

  // =========================================================================
  // 2. State Variables (grounded in `host-policy`'s `http.rs`, the host's `http.rs` and `effects.rs`)
  // =========================================================================

  /// Per-ask HTTP request execution state (`Request::fetch` / `Request::hop`).
  var reqState: int -> ReqState

  /// Ask identifiers already started by `Effects::start` kind 1.
  var usedReqs: Set[int]

  /// `Effects.flights: HashMap<u32, Flight>` mapping active ask id -> token generation.
  var flights: int -> int

  /// Ask identifiers cancelled by `Effects::cancel` (opcode 14).
  var cancelledReqs: Set[int]

  /// `Stop.flag: AtomicBool` (`host/src/effects.rs`).
  var stopFlag: int -> bool

  /// `Stop.abort: Mutex<Option<Abort>>` (`host/src/effects.rs`): guarded `HRequest`
  /// handle id (`NO_HANDLE` when unguarded or already closed by `Stop::cancel`).
  var stopGuardedHandle: int -> int

  /// All WinHTTP handles opened across all requests and redirect hops
  /// (`Handle` and `Guarded` in `host/src/effects/http.rs`).
  var winhttpHandles: int -> HandleRecord

  /// Monotonic native handle allocator (`nextHandleId >= 1`).
  var nextHandleId: int

  /// `Effects.completed: mpsc::Receiver<Completion>` (`host/src/effects.rs`).
  var completedQueue: List[CompletedMsg]

  // --- Ghost / Specification Observers for Safety Invariants ---------------

  /// Every network transmission sent via `WinHttpSendRequest`.
  var networkTransmissions: Set[NetworkTx]

  /// Ordered terminal outcomes delivered to Roc via `Effects::answer` per ask id.
  var deliveredTerminal: int -> List[TerminalKind]

  /// Ordered download progress byte counts delivered to Roc per ask id.
  var deliveredProgress: int -> List[int]

  /// Ghost flag: true if any progress chunk was delivered after terminal
  /// completion or after `Effects::cancel`.
  var progressAfterTerminalOrCancel: bool

  /// Ghost flag: true if any terminal answer was delivered after `Effects::cancel`.
  var terminalAfterCancel: bool

  /// Ghost flag: true if a request that hit any ceiling ever delivered `TermSuccess`.
  var truncatedSuccessDelivered: bool

  // =========================================================================
  // 3. Pure Helper Definitions
  // =========================================================================

  /// Default idle state for an unused request slot.
  pure val defaultReq: ReqState = {
    phase: WIdle,
    generation: 0,
    initialOrigin: ORIGIN_API_HTTPS,
    currentOrigin: ORIGIN_API_HTTPS,
    hasCredentials: false,
    hasProgress: false,
    redirects: 0,
    responseStatus: 0,
    streamedBytes: 0,
    sessionHandle: NO_HANDLE,
    connHandle: NO_HANDLE,
    reqHandle: NO_HANDLE,
    deniedByPolicy: false,
    malformedInput: false,
    exceededCeiling: false,
  }

  /// Remove key `k` from a map `m`.
  pure def removeKey(m: a -> b, k: a): a -> b =
    m.keys().exclude(Set(k)).mapBy(x => m.get(x))

  /// Exact origin allowlist predicate (`Policy::admits`, `host/crates/host-policy/src/http.rs`).
  pure def policyAdmits(o: Origin): bool =
    o.in(ALLOWED_ORIGINS)

  /// True iff `hdrs` passes `Request::target` validation and request header ceilings.
  pure def headersValid(hdrs: HeaderInput): bool =
    match hdrs {
      | HeadersInvalidOrRestricted => false
      | HeadersValid(h) =>
          h.count >= 0
          and h.count <= MAX_REQ_HEADER_COUNT
          and h.bytes >= 0
          and h.bytes <= MAX_REQ_HEADER_BYTES
    }

  /// True iff `hdrs` exceeds request header count or byte size ceilings.
  pure def headersExceedCeiling(hdrs: HeaderInput): bool =
    match hdrs {
      | HeadersInvalidOrRestricted => false
      | HeadersValid(h) =>
          h.count > MAX_REQ_HEADER_COUNT or h.bytes > MAX_REQ_HEADER_BYTES
    }

  /// True iff `hdrs` carries sensitive credentials (`Authorization` / `Cookie`).
  pure def headersHaveCredentials(hdrs: HeaderInput): bool =
    match hdrs {
      | HeadersInvalidOrRestricted => false
      | HeadersValid(h) => h.hasCredentials
    }

  /// True iff any child handle of `h` is still open in `hMap`.
  pure def hasOpenChild(hMap: int -> HandleRecord, h: HandleRecord): bool =
    match h.kind {
      | HRequest => false
      | HConnection =>
          hMap.keys().exists(cid => {
            val c = hMap.get(cid)
            c.reqId == h.reqId and c.hop == h.hop and c.kind == HRequest and c.isOpen
          })
      | HSession =>
          hMap.keys().exists(cid => {
            val c = hMap.get(cid)
            c.reqId == h.reqId and c.kind != HSession and c.isOpen
          })
    }

  /// Close handle `hid` in `hMap` (`WinHttpCloseHandle`), recording double-close
  /// (`closeCount > 1`) and parent-before-child close (`closedWhileChildOpen`).
  pure def closeHandle(hMap: int -> HandleRecord, hid: int): int -> HandleRecord =
    if (hid == NO_HANDLE or not(hid.in(hMap.keys()))) {
      hMap
    } else {
      val h = hMap.get(hid)
      val childStillOpen = hasOpenChild(hMap, h)
      hMap.put(hid, {
        ...h,
        isOpen: false,
        closeCount: h.closeCount + 1,
        closedWhileChildOpen: h.closedWhileChildOpen or childStillOpen,
      })
    }

  /// Mark a WinHTTP API call on handle `hid`, flagging `useAfterClose` if
  /// `hid` is already closed.
  pure def touchHandle(hMap: int -> HandleRecord, hid: int): int -> HandleRecord =
    if (hid == NO_HANDLE or not(hid.in(hMap.keys()))) {
      hMap
    } else {
      val h = hMap.get(hid)
      hMap.put(hid, {
        ...h,
        useAfterClose: h.useAfterClose or not(h.isOpen),
      })
    }

  /// Apply `Guarded::drop` -> `Stop::unguard` for request `id`:
  /// closes `reqHandle` if and only if `Stop::cancel` has not already taken
  /// and closed it.
  pure def unguardRequestHandle(
    hMap: int -> HandleRecord,
    guardedHid: int,
    reqHid: int
  ): int -> HandleRecord =
    if (guardedHid != NO_HANDLE and guardedHid == reqHid) {
      closeHandle(hMap, reqHid)
    } else {
      hMap
    }

  /// Close a hop's `request` (if guarded, via `unguard`; if unguarded, directly)
  /// followed by its parent `connection` handle.
  pure def closeHopHandles(
    hMap: int -> HandleRecord,
    req: ReqState,
    guardedHid: int,
    reqWasGuarded: bool
  ): int -> HandleRecord = {
    val afterReq =
      if (req.reqHandle == NO_HANDLE) hMap
      else if (reqWasGuarded) unguardRequestHandle(hMap, guardedHid, req.reqHandle)
      else closeHandle(hMap, req.reqHandle)
    closeHandle(afterReq, req.connHandle)
  }

  /// Close all handles owned by a request in child-before-parent order
  /// (`request` -> `connection` -> `session`).
  pure def closeAllReqHandles(
    hMap: int -> HandleRecord,
    req: ReqState,
    guardedHid: int,
    reqWasGuarded: bool
  ): int -> HandleRecord = {
    val afterHop = closeHopHandles(hMap, req, guardedHid, reqWasGuarded)
    closeHandle(afterHop, req.sessionHandle)
  }

  /// True iff a list of integers is monotonically non-decreasing.
  pure def isMonotonicNonDecreasing(xs: List[int]): bool =
    xs.indices().forall(i =>
      i == 0 or xs[i - 1] <= xs[i]
    )

  /// True iff `xs` contains any `TermSuccess(_)`.
  pure def hasSuccessOutcome(xs: List[TerminalKind]): bool =
    xs.indices().exists(i =>
      match xs[i] {
        | TermSuccess(_) => true
        | _ => false
      }
    )

  /// True iff a worker is in an inactive/terminal phase where zero handles may remain open.
  pure def isWorkerInactive(p: WorkerPhase): bool =
    p == WIdle or p == WPreFlightDone or p == WFinished

  // =========================================================================
  // 4. Actions
  // =========================================================================

  /// Initial clean host state (`Effects::new` with the sealed `Policy`).
  action init: bool = all {
    reqState' = REQ_IDS.mapBy(_ => defaultReq),
    usedReqs' = Set(),
    flights' = Map(),
    cancelledReqs' = Set(),
    stopFlag' = REQ_IDS.mapBy(_ => false),
    stopGuardedHandle' = REQ_IDS.mapBy(_ => NO_HANDLE),
    winhttpHandles' = Map(),
    nextHandleId' = 1,
    completedQueue' = List(),
    networkTransmissions' = Set(),
    deliveredTerminal' = REQ_IDS.mapBy(_ => List()),
    deliveredProgress' = REQ_IDS.mapBy(_ => List()),
    progressAfterTerminalOrCancel' = false,
    terminalAfterCancel' = false,
    truncatedSuccessDelivered' = false,
  }

  // --- 4a. UI Thread: HTTP Dispatch, Cancellation & Polling ----------------

  /// `Effects::start` kind 1 (`host/src/effects.rs`):
  /// 1. Validates method, headers, header ceilings, and URL (`Request::target`).
  /// 2. Enforces exact origin allowlist (`Policy::admits`) fail-closed before spawn.
  /// 3. Admits valid allowed requests into `flights` and spawns the worker.
  action startHttpRequest(
    id: int,
    url: InputUrl,
    hdrs: HeaderInput,
    hasProgress: bool
  ): bool = all {
    id.in(REQ_IDS),
    not(id.in(usedReqs)),
    val hdrOk = headersValid(hdrs)
    val hdrCeilingHit = headersExceedCeiling(hdrs)
    val creds = headersHaveCredentials(hdrs)
    match url {
      | UrlMalformed =>
          all {
            usedReqs' = usedReqs.union(Set(id)),
            reqState' = reqState.put(id, {
              ...defaultReq,
              phase: WPreFlightDone,
              generation: 1,
              hasCredentials: creds,
              hasProgress: hasProgress,
              malformedInput: true,
              exceededCeiling: hdrCeilingHit,
            }),
            deliveredTerminal' = deliveredTerminal.put(id, deliveredTerminal.get(id).append(TermError)),
            flights' = flights,
            cancelledReqs' = cancelledReqs,
            stopFlag' = stopFlag,
            stopGuardedHandle' = stopGuardedHandle,
            winhttpHandles' = winhttpHandles,
            nextHandleId' = nextHandleId,
            completedQueue' = completedQueue,
            networkTransmissions' = networkTransmissions,
            deliveredProgress' = deliveredProgress,
            progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
            terminalAfterCancel' = terminalAfterCancel,
            truncatedSuccessDelivered' = truncatedSuccessDelivered,
          }
      | UrlValid(origin) =>
          if (not(hdrOk)) {
            all {
              usedReqs' = usedReqs.union(Set(id)),
              reqState' = reqState.put(id, {
                ...defaultReq,
                phase: WPreFlightDone,
                generation: 1,
                initialOrigin: origin,
                currentOrigin: origin,
                hasCredentials: creds,
                hasProgress: hasProgress,
                malformedInput: not(hdrCeilingHit),
                exceededCeiling: hdrCeilingHit,
              }),
              deliveredTerminal' = deliveredTerminal.put(id, deliveredTerminal.get(id).append(TermError)),
              flights' = flights,
              cancelledReqs' = cancelledReqs,
              stopFlag' = stopFlag,
              stopGuardedHandle' = stopGuardedHandle,
              winhttpHandles' = winhttpHandles,
              nextHandleId' = nextHandleId,
              completedQueue' = completedQueue,
              networkTransmissions' = networkTransmissions,
              deliveredProgress' = deliveredProgress,
              progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
              terminalAfterCancel' = terminalAfterCancel,
              truncatedSuccessDelivered' = truncatedSuccessDelivered,
            }
          } else if (not(policyAdmits(origin))) {
            all {
              usedReqs' = usedReqs.union(Set(id)),
              reqState' = reqState.put(id, {
                ...defaultReq,
                phase: WPreFlightDone,
                generation: 1,
                initialOrigin: origin,
                currentOrigin: origin,
                hasCredentials: creds,
                hasProgress: hasProgress,
                deniedByPolicy: true,
              }),
              deliveredTerminal' = deliveredTerminal.put(id, deliveredTerminal.get(id).append(TermPolicyDenied)),
              flights' = flights,
              cancelledReqs' = cancelledReqs,
              stopFlag' = stopFlag,
              stopGuardedHandle' = stopGuardedHandle,
              winhttpHandles' = winhttpHandles,
              nextHandleId' = nextHandleId,
              completedQueue' = completedQueue,
              networkTransmissions' = networkTransmissions,
              deliveredProgress' = deliveredProgress,
              progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
              terminalAfterCancel' = terminalAfterCancel,
              truncatedSuccessDelivered' = truncatedSuccessDelivered,
            }
          } else {
            all {
              usedReqs' = usedReqs.union(Set(id)),
              flights' = flights.put(id, 1),
              reqState' = reqState.put(id, {
                ...defaultReq,
                phase: WSpawned,
                generation: 1,
                initialOrigin: origin,
                currentOrigin: origin,
                hasCredentials: creds,
                hasProgress: hasProgress,
              }),
              cancelledReqs' = cancelledReqs,
              stopFlag' = stopFlag,
              stopGuardedHandle' = stopGuardedHandle,
              winhttpHandles' = winhttpHandles,
              nextHandleId' = nextHandleId,
              completedQueue' = completedQueue,
              networkTransmissions' = networkTransmissions,
              deliveredTerminal' = deliveredTerminal,
              deliveredProgress' = deliveredProgress,
              progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
              terminalAfterCancel' = terminalAfterCancel,
              truncatedSuccessDelivered' = truncatedSuccessDelivered,
            }
          }
    },
  }

  /// `Effects::cancel(id)` -> `Stop::cancel()` (`host/src/effects.rs`):
  /// removes `id` from `flights`, sets `Stop.flag = true`, and atomically
  /// closes any currently guarded WinHTTP request handle under `Stop.abort`.
  action cancelRequest(id: int): bool = all {
    id.in(usedReqs),
    not(id.in(cancelledReqs)),
    val guardedHid = stopGuardedHandle.get(id)
    val nextHandles =
      if (guardedHid != NO_HANDLE) closeHandle(winhttpHandles, guardedHid)
      else winhttpHandles
    all {
      flights' = removeKey(flights, id),
      cancelledReqs' = cancelledReqs.union(Set(id)),
      stopFlag' = stopFlag.put(id, true),
      stopGuardedHandle' = stopGuardedHandle.put(id, NO_HANDLE),
      winhttpHandles' = nextHandles,
      reqState' = reqState,
      usedReqs' = usedReqs,
      nextHandleId' = nextHandleId,
      completedQueue' = completedQueue,
      networkTransmissions' = networkTransmissions,
      deliveredTerminal' = deliveredTerminal,
      deliveredProgress' = deliveredProgress,
      progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
      terminalAfterCancel' = terminalAfterCancel,
      truncatedSuccessDelivered' = truncatedSuccessDelivered,
    },
  }

  /// `Effects::poll` flight deadline expiry (`host/src/effects.rs`):
  /// removes `id` from `flights`, triggers `Stop::cancel()` (closing any
  /// guarded handle atomically), and delivers a single `TermTimeout` answer.
  action pollExpireTimeout(id: int): bool = all {
    id.in(flights.keys()),
    val guardedHid = stopGuardedHandle.get(id)
    val nextHandles =
      if (guardedHid != NO_HANDLE) closeHandle(winhttpHandles, guardedHid)
      else winhttpHandles
    all {
      flights' = removeKey(flights, id),
      stopFlag' = stopFlag.put(id, true),
      stopGuardedHandle' = stopGuardedHandle.put(id, NO_HANDLE),
      winhttpHandles' = nextHandles,
      deliveredTerminal' = deliveredTerminal.put(id, deliveredTerminal.get(id).append(TermTimeout)),
      terminalAfterCancel' = (terminalAfterCancel or id.in(cancelledReqs)),
      reqState' = reqState,
      usedReqs' = usedReqs,
      cancelledReqs' = cancelledReqs,
      nextHandleId' = nextHandleId,
      completedQueue' = completedQueue,
      networkTransmissions' = networkTransmissions,
      deliveredProgress' = deliveredProgress,
      progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
      truncatedSuccessDelivered' = truncatedSuccessDelivered,
    },
  }

  /// `Effects::poll` draining one entry from `Effects.completed`
  /// (`host/src/effects.rs`): suppresses any item whose flight was already
  /// cancelled, timed out, or completed; delivers `MsgProgress` while keeping
  /// the flight live, and removes the flight on `MsgTerminal`.
  action pollDrainOne: bool = all {
    completedQueue.length() > 0,
    val msg = completedQueue.head()
    val rest = completedQueue.tail()
    val id = msg.reqId
    val flightLive = id.in(flights.keys()) and flights.get(id) == msg.generation
    if (not(flightLive)) {
      all {
        completedQueue' = rest,
        reqState' = reqState,
        usedReqs' = usedReqs,
        flights' = flights,
        cancelledReqs' = cancelledReqs,
        stopFlag' = stopFlag,
        stopGuardedHandle' = stopGuardedHandle,
        winhttpHandles' = winhttpHandles,
        nextHandleId' = nextHandleId,
        networkTransmissions' = networkTransmissions,
        deliveredTerminal' = deliveredTerminal,
        deliveredProgress' = deliveredProgress,
        progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
        terminalAfterCancel' = terminalAfterCancel,
        truncatedSuccessDelivered' = truncatedSuccessDelivered,
      }
    } else {
      match msg.kind {
        | MsgProgress(bytes) =>
            val badProgress =
              id.in(cancelledReqs) or deliveredTerminal.get(id).length() > 0
            all {
              completedQueue' = rest,
              deliveredProgress' = deliveredProgress.put(id, deliveredProgress.get(id).append(bytes)),
              progressAfterTerminalOrCancel' = (progressAfterTerminalOrCancel or badProgress),
              reqState' = reqState,
              usedReqs' = usedReqs,
              flights' = flights,
              cancelledReqs' = cancelledReqs,
              stopFlag' = stopFlag,
              stopGuardedHandle' = stopGuardedHandle,
              winhttpHandles' = winhttpHandles,
              nextHandleId' = nextHandleId,
              networkTransmissions' = networkTransmissions,
              deliveredTerminal' = deliveredTerminal,
              terminalAfterCancel' = terminalAfterCancel,
              truncatedSuccessDelivered' = truncatedSuccessDelivered,
            }
        | MsgTerminal(term) =>
            val isSuccess = match term {
              | TermSuccess(_) => true
              | _ => false
            }
            val badTruncated = isSuccess and reqState.get(id).exceededCeiling
            all {
              completedQueue' = rest,
              flights' = removeKey(flights, id),
              deliveredTerminal' = deliveredTerminal.put(id, deliveredTerminal.get(id).append(term)),
              terminalAfterCancel' = (terminalAfterCancel or id.in(cancelledReqs)),
              truncatedSuccessDelivered' = (truncatedSuccessDelivered or badTruncated),
              reqState' = reqState,
              usedReqs' = usedReqs,
              cancelledReqs' = cancelledReqs,
              stopFlag' = stopFlag,
              stopGuardedHandle' = stopGuardedHandle,
              winhttpHandles' = winhttpHandles,
              nextHandleId' = nextHandleId,
              networkTransmissions' = networkTransmissions,
              deliveredProgress' = deliveredProgress,
              progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
            }
      }
    },
  }

  // --- 4b. Worker Thread: WinHTTP Session, Hop, Redirect & Streaming -------

  /// Worker enters `Request::fetch` (`host/src/effects/http.rs`):
  /// re-checks `Stop.flag` and `Policy::admits`, then opens a WinHTTP session
  /// handle (`WinHttpOpen`).
  action workerOpenSession(id: int): bool = all {
    id.in(REQ_IDS),
    reqState.get(id).phase == WSpawned,
    val req = reqState.get(id)
    if (stopFlag.get(id)) {
      all {
        reqState' = reqState.put(id, { ...req, phase: WFinished }),
        usedReqs' = usedReqs,
        flights' = flights,
        cancelledReqs' = cancelledReqs,
        stopFlag' = stopFlag,
        stopGuardedHandle' = stopGuardedHandle,
        winhttpHandles' = winhttpHandles,
        nextHandleId' = nextHandleId,
        completedQueue' = completedQueue,
        networkTransmissions' = networkTransmissions,
        deliveredTerminal' = deliveredTerminal,
        deliveredProgress' = deliveredProgress,
        progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
        terminalAfterCancel' = terminalAfterCancel,
        truncatedSuccessDelivered' = truncatedSuccessDelivered,
      }
    } else if (not(policyAdmits(req.currentOrigin))) {
      all {
        reqState' = reqState.put(id, { ...req, phase: WFinished, deniedByPolicy: true }),
        completedQueue' = completedQueue.append({
          reqId: id,
          generation: req.generation,
          kind: MsgTerminal(TermPolicyDenied),
        }),
        usedReqs' = usedReqs,
        flights' = flights,
        cancelledReqs' = cancelledReqs,
        stopFlag' = stopFlag,
        stopGuardedHandle' = stopGuardedHandle,
        winhttpHandles' = winhttpHandles,
        nextHandleId' = nextHandleId,
        networkTransmissions' = networkTransmissions,
        deliveredTerminal' = deliveredTerminal,
        deliveredProgress' = deliveredProgress,
        progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
        terminalAfterCancel' = terminalAfterCancel,
        truncatedSuccessDelivered' = truncatedSuccessDelivered,
      }
    } else {
      val sid = nextHandleId
      val sRec: HandleRecord = {
        reqId: id,
        kind: HSession,
        hop: 0,
        isOpen: true,
        closeCount: 0,
        useAfterClose: false,
        closedWhileChildOpen: false,
      }
      all {
        winhttpHandles' = winhttpHandles.put(sid, sRec),
        nextHandleId' = nextHandleId + 1,
        reqState' = reqState.put(id, {
          ...req,
          phase: WSessionOpen,
          sessionHandle: sid,
        }),
        usedReqs' = usedReqs,
        flights' = flights,
        cancelledReqs' = cancelledReqs,
        stopFlag' = stopFlag,
        stopGuardedHandle' = stopGuardedHandle,
        completedQueue' = completedQueue,
        networkTransmissions' = networkTransmissions,
        deliveredTerminal' = deliveredTerminal,
        deliveredProgress' = deliveredProgress,
        progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
        terminalAfterCancel' = terminalAfterCancel,
        truncatedSuccessDelivered' = truncatedSuccessDelivered,
      }
    },
  }

  /// Worker starts a hop (`Request::hop`, `host/src/effects/http.rs`):
  /// checks `remaining(deadline, stop)`, opens `connection` (`WinHttpConnect`)
  /// and local unguarded `request` (`WinHttpOpenRequest`), and configures
  /// `WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_AUTHENTICATION` before
  /// exposing the handle to `Stop::guard`.
  action workerOpenHop(id: int): bool = all {
    id.in(REQ_IDS),
    reqState.get(id).phase == WSessionOpen,
    val req = reqState.get(id)
    if (stopFlag.get(id)) {
      val nextHandles = closeHandle(winhttpHandles, req.sessionHandle)
      all {
        winhttpHandles' = nextHandles,
        reqState' = reqState.put(id, {
          ...req,
          phase: WFinished,
          sessionHandle: NO_HANDLE,
        }),
        usedReqs' = usedReqs,
        flights' = flights,
        cancelledReqs' = cancelledReqs,
        stopFlag' = stopFlag,
        stopGuardedHandle' = stopGuardedHandle,
        nextHandleId' = nextHandleId,
        completedQueue' = completedQueue,
        networkTransmissions' = networkTransmissions,
        deliveredTerminal' = deliveredTerminal,
        deliveredProgress' = deliveredProgress,
        progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
        terminalAfterCancel' = terminalAfterCancel,
        truncatedSuccessDelivered' = truncatedSuccessDelivered,
      }
    } else {
      val cid = nextHandleId
      val rid = nextHandleId + 1
      val cRec: HandleRecord = {
        reqId: id,
        kind: HConnection,
        hop: req.redirects,
        isOpen: true,
        closeCount: 0,
        useAfterClose: false,
        closedWhileChildOpen: false,
      }
      val rRec: HandleRecord = {
        reqId: id,
        kind: HRequest,
        hop: req.redirects,
        isOpen: true,
        closeCount: 0,
        useAfterClose: false,
        closedWhileChildOpen: false,
      }
      val hTouched = touchHandle(winhttpHandles, req.sessionHandle)
      all {
        winhttpHandles' = hTouched.put(cid, cRec).put(rid, rRec),
        nextHandleId' = nextHandleId + 2,
        reqState' = reqState.put(id, {
          ...req,
          phase: WConnecting,
          connHandle: cid,
          reqHandle: rid,
        }),
        usedReqs' = usedReqs,
        flights' = flights,
        cancelledReqs' = cancelledReqs,
        stopFlag' = stopFlag,
        stopGuardedHandle' = stopGuardedHandle,
        completedQueue' = completedQueue,
        networkTransmissions' = networkTransmissions,
        deliveredTerminal' = deliveredTerminal,
        deliveredProgress' = deliveredProgress,
        progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
        terminalAfterCancel' = terminalAfterCancel,
        truncatedSuccessDelivered' = truncatedSuccessDelivered,
      }
    },
  }

  /// Worker guards the configured request handle (`Guarded::new` -> `Stop::guard`)
  /// and calls `WinHttpSendRequest` (`host/src/effects/http.rs`):
  /// - If `Stop.flag` is already set, `Guarded::new` returns `Err(Interrupted)`
  ///   and drops `request`, `connection`, and `session` in strict child-first order
  ///   with zero network transmission.
  /// - Otherwise publishes `reqHandle` into `stopGuardedHandle` and transmits to
  ///   `req.currentOrigin`.
  action workerGuardAndSend(id: int): bool = all {
    id.in(REQ_IDS),
    reqState.get(id).phase == WConnecting,
    val req = reqState.get(id)
    if (stopFlag.get(id)) {
      val nextHandles = closeAllReqHandles(winhttpHandles, req, NO_HANDLE, false)
      all {
        winhttpHandles' = nextHandles,
        reqState' = reqState.put(id, {
          ...req,
          phase: WFinished,
          reqHandle: NO_HANDLE,
          connHandle: NO_HANDLE,
          sessionHandle: NO_HANDLE,
        }),
        usedReqs' = usedReqs,
        flights' = flights,
        cancelledReqs' = cancelledReqs,
        stopFlag' = stopFlag,
        stopGuardedHandle' = stopGuardedHandle,
        nextHandleId' = nextHandleId,
        completedQueue' = completedQueue,
        networkTransmissions' = networkTransmissions,
        deliveredTerminal' = deliveredTerminal,
        deliveredProgress' = deliveredProgress,
        progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
        terminalAfterCancel' = terminalAfterCancel,
        truncatedSuccessDelivered' = truncatedSuccessDelivered,
      }
    } else {
      val hTouched = touchHandle(winhttpHandles, req.reqHandle)
      val tx: NetworkTx = {
        reqId: id,
        origin: req.currentOrigin,
        initialOrigin: req.initialOrigin,
        sentCredentials: req.hasCredentials,
        hop: req.redirects,
      }
      all {
        winhttpHandles' = hTouched,
        stopGuardedHandle' = stopGuardedHandle.put(id, req.reqHandle),
        networkTransmissions' = networkTransmissions.union(Set(tx)),
        reqState' = reqState.put(id, { ...req, phase: WSent }),
        usedReqs' = usedReqs,
        flights' = flights,
        cancelledReqs' = cancelledReqs,
        stopFlag' = stopFlag,
        nextHandleId' = nextHandleId,
        completedQueue' = completedQueue,
        deliveredTerminal' = deliveredTerminal,
        deliveredProgress' = deliveredProgress,
        progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
        terminalAfterCancel' = terminalAfterCancel,
        truncatedSuccessDelivered' = truncatedSuccessDelivered,
      }
    },
  }

  /// Worker checks `remaining(deadline, stop)`, receives response headers
  /// (`WinHttpReceiveResponse` + `WinHttpQueryHeaders` + `response_headers`),
  /// enforces `MAX_RESP_HEADER_BYTES`, and evaluates `redirect_target` +
  /// `Policy::admits` + same-origin check + `MAX_REDIRECTS` (`host/src/effects/http.rs`).
  action workerReceiveAndInspectHeaders(
    id: int,
    respHeaderBytes: int,
    redirectLoc: RedirectLocation
  ): bool = all {
    id.in(REQ_IDS),
    respHeaderBytes.in(RESP_HEADER_SIZES),
    reqState.get(id).phase == WSent,
    val req = reqState.get(id)
    val guardedHid = stopGuardedHandle.get(id)
    if (stopFlag.get(id)) {
      val nextHandles = closeAllReqHandles(winhttpHandles, req, guardedHid, true)
      all {
        winhttpHandles' = nextHandles,
        stopGuardedHandle' = stopGuardedHandle.put(id, NO_HANDLE),
        reqState' = reqState.put(id, {
          ...req,
          phase: WFinished,
          reqHandle: NO_HANDLE,
          connHandle: NO_HANDLE,
          sessionHandle: NO_HANDLE,
        }),
        usedReqs' = usedReqs,
        flights' = flights,
        cancelledReqs' = cancelledReqs,
        stopFlag' = stopFlag,
        nextHandleId' = nextHandleId,
        completedQueue' = completedQueue,
        networkTransmissions' = networkTransmissions,
        deliveredTerminal' = deliveredTerminal,
        deliveredProgress' = deliveredProgress,
        progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
        terminalAfterCancel' = terminalAfterCancel,
        truncatedSuccessDelivered' = truncatedSuccessDelivered,
      }
    } else {
      val hTouched = touchHandle(winhttpHandles, req.reqHandle)
      if (respHeaderBytes > MAX_RESP_HEADER_BYTES) {
        val nextHandles = closeAllReqHandles(hTouched, req, guardedHid, true)
        all {
          winhttpHandles' = nextHandles,
          stopGuardedHandle' = stopGuardedHandle.put(id, NO_HANDLE),
          reqState' = reqState.put(id, {
            ...req,
            phase: WFinished,
            reqHandle: NO_HANDLE,
            connHandle: NO_HANDLE,
            sessionHandle: NO_HANDLE,
            exceededCeiling: true,
          }),
          completedQueue' = completedQueue.append({
            reqId: id,
            generation: req.generation,
            kind: MsgTerminal(TermError),
          }),
          usedReqs' = usedReqs,
          flights' = flights,
          cancelledReqs' = cancelledReqs,
          stopFlag' = stopFlag,
          nextHandleId' = nextHandleId,
          networkTransmissions' = networkTransmissions,
          deliveredTerminal' = deliveredTerminal,
          deliveredProgress' = deliveredProgress,
          progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
          terminalAfterCancel' = terminalAfterCancel,
          truncatedSuccessDelivered' = truncatedSuccessDelivered,
        }
      } else {
        match redirectLoc {
          | LocMalformed =>
              val nextHandles = closeAllReqHandles(hTouched, req, guardedHid, true)
              all {
                winhttpHandles' = nextHandles,
                stopGuardedHandle' = stopGuardedHandle.put(id, NO_HANDLE),
                reqState' = reqState.put(id, {
                  ...req,
                  phase: WFinished,
                  reqHandle: NO_HANDLE,
                  connHandle: NO_HANDLE,
                  sessionHandle: NO_HANDLE,
                }),
                completedQueue' = completedQueue.append({
                  reqId: id,
                  generation: req.generation,
                  kind: MsgTerminal(TermError),
                }),
                usedReqs' = usedReqs,
                flights' = flights,
                cancelledReqs' = cancelledReqs,
                stopFlag' = stopFlag,
                nextHandleId' = nextHandleId,
                networkTransmissions' = networkTransmissions,
                deliveredTerminal' = deliveredTerminal,
                deliveredProgress' = deliveredProgress,
                progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
                terminalAfterCancel' = terminalAfterCancel,
                truncatedSuccessDelivered' = truncatedSuccessDelivered,
              }
          | LocTarget(nextOrigin) =>
              if (not(policyAdmits(nextOrigin))) {
                val nextHandles = closeAllReqHandles(hTouched, req, guardedHid, true)
                all {
                  winhttpHandles' = nextHandles,
                  stopGuardedHandle' = stopGuardedHandle.put(id, NO_HANDLE),
                  reqState' = reqState.put(id, {
                    ...req,
                    phase: WFinished,
                    reqHandle: NO_HANDLE,
                    connHandle: NO_HANDLE,
                    sessionHandle: NO_HANDLE,
                    deniedByPolicy: true,
                  }),
                  completedQueue' = completedQueue.append({
                    reqId: id,
                    generation: req.generation,
                    kind: MsgTerminal(TermPolicyDenied),
                  }),
                  usedReqs' = usedReqs,
                  flights' = flights,
                  cancelledReqs' = cancelledReqs,
                  stopFlag' = stopFlag,
                  nextHandleId' = nextHandleId,
                  networkTransmissions' = networkTransmissions,
                  deliveredTerminal' = deliveredTerminal,
                  deliveredProgress' = deliveredProgress,
                  progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
                  terminalAfterCancel' = terminalAfterCancel,
                  truncatedSuccessDelivered' = truncatedSuccessDelivered,
                }
              } else if (nextOrigin == req.currentOrigin) {
                if (req.redirects == MAX_REDIRECTS) {
                  val nextHandles = closeAllReqHandles(hTouched, req, guardedHid, true)
                  all {
                    winhttpHandles' = nextHandles,
                    stopGuardedHandle' = stopGuardedHandle.put(id, NO_HANDLE),
                    reqState' = reqState.put(id, {
                      ...req,
                      phase: WFinished,
                      reqHandle: NO_HANDLE,
                      connHandle: NO_HANDLE,
                      sessionHandle: NO_HANDLE,
                      exceededCeiling: true,
                    }),
                    completedQueue' = completedQueue.append({
                      reqId: id,
                      generation: req.generation,
                      kind: MsgTerminal(TermError),
                    }),
                    usedReqs' = usedReqs,
                    flights' = flights,
                    cancelledReqs' = cancelledReqs,
                    stopFlag' = stopFlag,
                    nextHandleId' = nextHandleId,
                    networkTransmissions' = networkTransmissions,
                    deliveredTerminal' = deliveredTerminal,
                    deliveredProgress' = deliveredProgress,
                    progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
                    terminalAfterCancel' = terminalAfterCancel,
                    truncatedSuccessDelivered' = truncatedSuccessDelivered,
                  }
                } else {
                  // Same-origin redirect within ceiling: close this hop's
                  // request & connection handles and loop to the next hop.
                  val nextHandles = closeHopHandles(hTouched, req, guardedHid, true)
                  all {
                    winhttpHandles' = nextHandles,
                    stopGuardedHandle' = stopGuardedHandle.put(id, NO_HANDLE),
                    reqState' = reqState.put(id, {
                      ...req,
                      phase: WSessionOpen,
                      currentOrigin: nextOrigin,
                      redirects: req.redirects + 1,
                      reqHandle: NO_HANDLE,
                      connHandle: NO_HANDLE,
                    }),
                    usedReqs' = usedReqs,
                    flights' = flights,
                    cancelledReqs' = cancelledReqs,
                    stopFlag' = stopFlag,
                    nextHandleId' = nextHandleId,
                    completedQueue' = completedQueue,
                    networkTransmissions' = networkTransmissions,
                    deliveredTerminal' = deliveredTerminal,
                    deliveredProgress' = deliveredProgress,
                    progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
                    terminalAfterCancel' = terminalAfterCancel,
                    truncatedSuccessDelivered' = truncatedSuccessDelivered,
                  }
                }
              } else {
                // Cross-origin redirect to another allowed origin: do NOT
                // follow automatically; deliver the 302 response directly.
                all {
                  winhttpHandles' = hTouched,
                  reqState' = reqState.put(id, {
                    ...req,
                    phase: WStreaming,
                    responseStatus: 302,
                  }),
                  usedReqs' = usedReqs,
                  flights' = flights,
                  cancelledReqs' = cancelledReqs,
                  stopFlag' = stopFlag,
                  stopGuardedHandle' = stopGuardedHandle,
                  nextHandleId' = nextHandleId,
                  completedQueue' = completedQueue,
                  networkTransmissions' = networkTransmissions,
                  deliveredTerminal' = deliveredTerminal,
                  deliveredProgress' = deliveredProgress,
                  progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
                  terminalAfterCancel' = terminalAfterCancel,
                  truncatedSuccessDelivered' = truncatedSuccessDelivered,
                }
              }
          | LocNone =>
              all {
                winhttpHandles' = hTouched,
                reqState' = reqState.put(id, {
                  ...req,
                  phase: WStreaming,
                  responseStatus: 200,
                }),
                usedReqs' = usedReqs,
                flights' = flights,
                cancelledReqs' = cancelledReqs,
                stopFlag' = stopFlag,
                stopGuardedHandle' = stopGuardedHandle,
                nextHandleId' = nextHandleId,
                completedQueue' = completedQueue,
                networkTransmissions' = networkTransmissions,
                deliveredTerminal' = deliveredTerminal,
                deliveredProgress' = deliveredProgress,
                progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
                terminalAfterCancel' = terminalAfterCancel,
                truncatedSuccessDelivered' = truncatedSuccessDelivered,
              }
        }
      }
    },
  }

  /// Worker reads one body chunk (`WinHttpReadData`, `host/src/effects/http.rs`):
  /// enforces `MAX_BODY_BYTES` strictly before extending the body or reporting
  /// `Outcome::Progress`; exceeding the ceiling aborts with `TermError` and
  /// closes all handles cleanly without delivering truncated success.
  action workerReadChunk(id: int, chunkBytes: int, emitProgress: bool): bool = all {
    id.in(REQ_IDS),
    chunkBytes.in(CHUNK_SIZES),
    reqState.get(id).phase == WStreaming,
    val req = reqState.get(id)
    val guardedHid = stopGuardedHandle.get(id)
    if (stopFlag.get(id)) {
      val nextHandles = closeAllReqHandles(winhttpHandles, req, guardedHid, true)
      all {
        winhttpHandles' = nextHandles,
        stopGuardedHandle' = stopGuardedHandle.put(id, NO_HANDLE),
        reqState' = reqState.put(id, {
          ...req,
          phase: WFinished,
          reqHandle: NO_HANDLE,
          connHandle: NO_HANDLE,
          sessionHandle: NO_HANDLE,
        }),
        usedReqs' = usedReqs,
        flights' = flights,
        cancelledReqs' = cancelledReqs,
        stopFlag' = stopFlag,
        nextHandleId' = nextHandleId,
        completedQueue' = completedQueue,
        networkTransmissions' = networkTransmissions,
        deliveredTerminal' = deliveredTerminal,
        deliveredProgress' = deliveredProgress,
        progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
        terminalAfterCancel' = terminalAfterCancel,
        truncatedSuccessDelivered' = truncatedSuccessDelivered,
      }
    } else {
      val hTouched = touchHandle(winhttpHandles, req.reqHandle)
      val nextBytes = req.streamedBytes + chunkBytes
      if (nextBytes > MAX_BODY_BYTES) {
        val nextHandles = closeAllReqHandles(hTouched, req, guardedHid, true)
        all {
          winhttpHandles' = nextHandles,
          stopGuardedHandle' = stopGuardedHandle.put(id, NO_HANDLE),
          reqState' = reqState.put(id, {
            ...req,
            phase: WFinished,
            reqHandle: NO_HANDLE,
            connHandle: NO_HANDLE,
            sessionHandle: NO_HANDLE,
            exceededCeiling: true,
          }),
          completedQueue' = completedQueue.append({
            reqId: id,
            generation: req.generation,
            kind: MsgTerminal(TermError),
          }),
          usedReqs' = usedReqs,
          flights' = flights,
          cancelledReqs' = cancelledReqs,
          stopFlag' = stopFlag,
          nextHandleId' = nextHandleId,
          networkTransmissions' = networkTransmissions,
          deliveredTerminal' = deliveredTerminal,
          deliveredProgress' = deliveredProgress,
          progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
          terminalAfterCancel' = terminalAfterCancel,
          truncatedSuccessDelivered' = truncatedSuccessDelivered,
        }
      } else {
        val shouldReport = req.hasProgress and emitProgress and completedQueue.length() < 8
        all {
          winhttpHandles' = hTouched,
          reqState' = reqState.put(id, { ...req, streamedBytes: nextBytes }),
          completedQueue' =
            if (shouldReport)
              completedQueue.append({
                reqId: id,
                generation: req.generation,
                kind: MsgProgress(nextBytes),
              })
            else
              completedQueue,
          usedReqs' = usedReqs,
          flights' = flights,
          cancelledReqs' = cancelledReqs,
          stopFlag' = stopFlag,
          stopGuardedHandle' = stopGuardedHandle,
          nextHandleId' = nextHandleId,
          networkTransmissions' = networkTransmissions,
          deliveredTerminal' = deliveredTerminal,
          deliveredProgress' = deliveredProgress,
          progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
          terminalAfterCancel' = terminalAfterCancel,
          truncatedSuccessDelivered' = truncatedSuccessDelivered,
        }
      }
    },
  }

  /// Worker observes EOF (`count == 0` in `WinHttpReadData`), drops `request`,
  /// `connection`, and `session` in child-first order, optionally emits final
  /// download progress before enqueueing `TermSuccess` (`host/src/effects/http.rs`).
  action workerFinishStream(id: int): bool = all {
    id.in(REQ_IDS),
    reqState.get(id).phase == WStreaming,
    val req = reqState.get(id)
    val guardedHid = stopGuardedHandle.get(id)
    if (stopFlag.get(id)) {
      val nextHandles = closeAllReqHandles(winhttpHandles, req, guardedHid, true)
      all {
        winhttpHandles' = nextHandles,
        stopGuardedHandle' = stopGuardedHandle.put(id, NO_HANDLE),
        reqState' = reqState.put(id, {
          ...req,
          phase: WFinished,
          reqHandle: NO_HANDLE,
          connHandle: NO_HANDLE,
          sessionHandle: NO_HANDLE,
        }),
        usedReqs' = usedReqs,
        flights' = flights,
        cancelledReqs' = cancelledReqs,
        stopFlag' = stopFlag,
        nextHandleId' = nextHandleId,
        completedQueue' = completedQueue,
        networkTransmissions' = networkTransmissions,
        deliveredTerminal' = deliveredTerminal,
        deliveredProgress' = deliveredProgress,
        progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
        terminalAfterCancel' = terminalAfterCancel,
        truncatedSuccessDelivered' = truncatedSuccessDelivered,
      }
    } else {
      val hTouched = touchHandle(winhttpHandles, req.reqHandle)
      val nextHandles = closeAllReqHandles(hTouched, req, guardedHid, true)
      val withFinalProgress =
        if (req.hasProgress)
          completedQueue.append({
            reqId: id,
            generation: req.generation,
            kind: MsgProgress(req.streamedBytes),
          })
        else
          completedQueue
      val withTerminal = withFinalProgress.append({
        reqId: id,
        generation: req.generation,
        kind: MsgTerminal(TermSuccess({
          status: req.responseStatus,
          bodyBytes: req.streamedBytes,
        })),
      })
      all {
        winhttpHandles' = nextHandles,
        stopGuardedHandle' = stopGuardedHandle.put(id, NO_HANDLE),
        reqState' = reqState.put(id, {
          ...req,
          phase: WFinished,
          reqHandle: NO_HANDLE,
          connHandle: NO_HANDLE,
          sessionHandle: NO_HANDLE,
        }),
        completedQueue' = withTerminal,
        usedReqs' = usedReqs,
        flights' = flights,
        cancelledReqs' = cancelledReqs,
        stopFlag' = stopFlag,
        nextHandleId' = nextHandleId,
        networkTransmissions' = networkTransmissions,
        deliveredTerminal' = deliveredTerminal,
        deliveredProgress' = deliveredProgress,
        progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
        terminalAfterCancel' = terminalAfterCancel,
        truncatedSuccessDelivered' = truncatedSuccessDelivered,
      }
    },
  }

  /// Worker hits a transport error or WinHTTP timeout at any active phase:
  /// unwinds and closes all open handles cleanly in child-first order and
  /// enqueues `TermError` or `TermTimeout` iff not cancelled.
  action workerTransportFail(id: int, timedOut: bool): bool = all {
    id.in(REQ_IDS),
    val req = reqState.get(id)
    val active =
      req.phase == WSessionOpen
      or req.phase == WConnecting
      or req.phase == WSent
      or req.phase == WStreaming
    val guardedHid = stopGuardedHandle.get(id)
    val reqWasGuarded = req.phase == WSent or req.phase == WStreaming
    val nextHandles = closeAllReqHandles(winhttpHandles, req, guardedHid, reqWasGuarded)
    val term = if (timedOut) TermTimeout else TermError
    val nextQueue =
      if (stopFlag.get(id)) completedQueue
      else completedQueue.append({
        reqId: id,
        generation: req.generation,
        kind: MsgTerminal(term),
      })
    all {
      active,
      winhttpHandles' = nextHandles,
      stopGuardedHandle' = stopGuardedHandle.put(id, NO_HANDLE),
      reqState' = reqState.put(id, {
        ...req,
        phase: WFinished,
        reqHandle: NO_HANDLE,
        connHandle: NO_HANDLE,
        sessionHandle: NO_HANDLE,
      }),
      completedQueue' = nextQueue,
      usedReqs' = usedReqs,
      flights' = flights,
      cancelledReqs' = cancelledReqs,
      stopFlag' = stopFlag,
      nextHandleId' = nextHandleId,
      networkTransmissions' = networkTransmissions,
      deliveredTerminal' = deliveredTerminal,
      deliveredProgress' = deliveredProgress,
      progressAfterTerminalOrCancel' = progressAfterTerminalOrCancel,
      terminalAfterCancel' = terminalAfterCancel,
      truncatedSuccessDelivered' = truncatedSuccessDelivered,
    },
  }

  // --- 4c. Subsystem-Grouped Step Relations --------------------------------

  /// UI-thread HTTP dispatch, cancellation, deadline expiry, and polling.
  /// Splits admitted vs general starts so simulation reaches deep multi-hop
  /// redirects and streaming alongside pre-flight rejection and cancellation.
  action uiStep: bool = any {
    {
      nondet id = REQ_IDS.oneOf()
      nondet origin = ALLOWED_ORIGINS.oneOf()
      nondet hdrs = VALID_HEADER_INPUTS.oneOf()
      nondet prog = Set(false, true).oneOf()
      startHttpRequest(id, UrlValid(origin), hdrs, prog)
    },
    {
      nondet id = REQ_IDS.oneOf()
      nondet url = URL_INPUTS.oneOf()
      nondet hdrs = HEADER_INPUTS.oneOf()
      nondet prog = Set(false, true).oneOf()
      startHttpRequest(id, url, hdrs, prog)
    },
    { nondet id = REQ_IDS.oneOf(); cancelRequest(id) },
    { nondet id = REQ_IDS.oneOf(); pollExpireTimeout(id) },
    pollDrainOne,
  }

  /// Worker-thread session setup, hop connection, guarding, and redirect checks.
  action workerHopStep: bool = any {
    { nondet id = REQ_IDS.oneOf(); workerOpenSession(id) },
    { nondet id = REQ_IDS.oneOf(); workerOpenHop(id) },
    { nondet id = REQ_IDS.oneOf(); workerGuardAndSend(id) },
    {
      nondet id = REQ_IDS.oneOf()
      nondet hBytes = RESP_HEADER_SIZES.oneOf()
      nondet loc = REDIRECT_LOCATIONS.oneOf()
      workerReceiveAndInspectHeaders(id, hBytes, loc)
    },
  }

  /// Worker-thread body streaming, EOF completion, and transport error unwinding.
  action workerStreamStep: bool = any {
    {
      nondet id = REQ_IDS.oneOf()
      nondet chunk = CHUNK_SIZES.oneOf()
      nondet emit = Set(false, true).oneOf()
      workerReadChunk(id, chunk, emit)
    },
    { nondet id = REQ_IDS.oneOf(); workerFinishStream(id) },
    {
      nondet id = REQ_IDS.oneOf()
      nondet timedOut = Set(false, true).oneOf()
      workerTransportFail(id, timedOut)
    },
  }

  /// Top-level step relation balanced across UI, hop/policy, and streaming subsystems.
  action step: bool = any {
    uiStep,
    workerHopStep,
    workerStreamStep,
  }

  // =========================================================================
  // 5. Safety Invariants
  // =========================================================================

  /// Structural and domain well-formedness.
  val invTypeOk: bool = and {
    usedReqs.subseteq(REQ_IDS),
    cancelledReqs.subseteq(usedReqs),
    flights.keys().subseteq(usedReqs),
    nextHandleId >= 1,
    completedQueue.indices().forall(i => completedQueue[i].reqId.in(usedReqs)),
    REQ_IDS.forall(id => {
      val r = reqState.get(id)
      and {
        r.redirects >= 0,
        r.streamedBytes >= 0,
      }
    }),
  }

  /// Exact origin allowlist enforcement and credential isolation:
  /// - Every initial request AND every redirect hop transmitted via
  ///   `WinHttpSendRequest` strictly matches an origin in `ALLOWED_ORIGINS`
  ///   (exact `(scheme, host, port)` tuple).
  /// - Cross-origin, scheme-downgrade, and port-mismatch redirects never
  ///   transmit a network request or leak credentials/headers to another origin
  ///   (even when that other origin is also in `ALLOWED_ORIGINS`).
  val invOriginAllowlistAndNoCredentialLeak: bool =
    networkTransmissions.forall(tx => and {
      policyAdmits(tx.origin),
      tx.origin == tx.initialOrigin,
      tx.hop >= 0,
      tx.hop <= MAX_REDIRECTS,
    })

  /// Strict ceiling enforcement across redirects, headers, and response body:
  /// - Redirect hop count never exceeds `MAX_REDIRECTS`.
  /// - Streamed response bytes and delivered progress / success payloads never
  ///   exceed `MAX_BODY_BYTES`.
  /// - Exceeding any ceiling terminates with an error and never delivers a
  ///   truncated `TermSuccess`.
  val invCeilingsEnforced: bool = and {
    not(truncatedSuccessDelivered),
    REQ_IDS.forall(id => {
      val r = reqState.get(id)
      val terms = deliveredTerminal.get(id)
      val progs = deliveredProgress.get(id)
      and {
        r.redirects <= MAX_REDIRECTS,
        r.streamedBytes <= MAX_BODY_BYTES,
        progs.indices().forall(i => progs[i] >= 0 and progs[i] <= MAX_BODY_BYTES),
        terms.indices().forall(i =>
          match terms[i] {
            | TermSuccess(s) => s.bodyBytes >= 0 and s.bodyBytes <= MAX_BODY_BYTES
            | _ => true
          }
        ),
        r.exceededCeiling implies not(hasSuccessOutcome(terms)),
      }
    }),
  }

  /// Fail-closed denial:
  /// - Denied initial requests or malformed requests never emit any network
  ///   transmission and never deliver `TermSuccess`.
  /// - Requests denied on a redirect hop never emit a network transmission to
  ///   any disallowed origin and never deliver `TermSuccess`.
  val invFailClosedDenial: bool =
    REQ_IDS.forall(id => {
      val r = reqState.get(id)
      val terms = deliveredTerminal.get(id)
      and {
        (r.deniedByPolicy or r.malformedInput) implies not(hasSuccessOutcome(terms)),
        (r.phase == WPreFlightDone) implies and {
          networkTransmissions.forall(tx => tx.reqId != id),
          winhttpHandles.keys().forall(hid => winhttpHandles.get(hid).reqId != id),
        },
      }
    })

  /// WinHTTP handle lifetime safety under `Stop::cancel` and early exits:
  /// - Every opened handle is closed at most once (zero double-close).
  /// - No handle is ever used after close (`not(useAfterClose)`).
  /// - Child handles (`HRequest`) strictly close before parent handles
  ///   (`HConnection`, `HSession`).
  /// - Once `Stop.flag` is set, no handle remains guarded in `Stop.abort`.
  /// - Once a worker terminates (or never spawns), every handle it opened is
  ///   closed exactly once (zero handle leaks).
  val invHandleLifetimeSafe: bool = and {
    winhttpHandles.keys().forall(hid => {
      val h = winhttpHandles.get(hid)
      and {
        h.closeCount >= 0,
        h.closeCount <= 1,
        (not(h.isOpen)) == (h.closeCount == 1),
        not(h.useAfterClose),
        not(h.closedWhileChildOpen),
      }
    }),
    REQ_IDS.forall(id => {
      val r = reqState.get(id)
      and {
        stopFlag.get(id) implies (stopGuardedHandle.get(id) == NO_HANDLE),
        isWorkerInactive(r.phase) implies and {
          stopGuardedHandle.get(id) == NO_HANDLE,
          winhttpHandles.keys().forall(hid =>
            winhttpHandles.get(hid).reqId == id implies (
              not(winhttpHandles.get(hid).isOpen)
              and winhttpHandles.get(hid).closeCount == 1
            )
          ),
        },
      }
    }),
  }

  /// Streaming progress and terminal delivery ordering guarantees:
  /// - At most one terminal outcome is delivered per request.
  /// - No progress chunk is delivered after terminal completion or cancellation.
  /// - No terminal outcome is delivered after `Effects::cancel`.
  /// - Delivered progress byte counts are monotonically non-decreasing.
  val invStreamingAndTerminalOrder: bool = and {
    not(progressAfterTerminalOrCancel),
    not(terminalAfterCancel),
    REQ_IDS.forall(id => and {
      deliveredTerminal.get(id).length() <= 1,
      isMonotonicNonDecreasing(deliveredProgress.get(id)),
      id.in(cancelledReqs) implies not(id.in(flights.keys())),
    }),
  }

  /// Top-level conjunction of all safety invariants.
  val allInvariants: bool = and {
    invTypeOk,
    invOriginAllowlistAndNoCredentialLeak,
    invCeilingsEnforced,
    invFailClosedDenial,
    invHandleLifetimeSafe,
    invStreamingAndTerminalOrder,
  }

  // =========================================================================
  // 6. Witness Tests (`quint test models/http_policy.qnt`)
  // =========================================================================

  /// Allowed initial origin -> same-origin redirect (hop 1) -> streaming body
  /// chunks with progress -> final `TermSuccess`; all handles closed exactly once.
  run sameOriginRedirectAndStreamSuccessTest =
    init
      .then(startHttpRequest(
        1,
        UrlValid(ORIGIN_API_HTTPS),
        HeadersValid({ count: 2, bytes: 3, hasCredentials: true }),
        true
      ))
      .then(workerOpenSession(1))
      .then(workerOpenHop(1))
      .then(workerGuardAndSend(1))
      // Hop 0 returns same-origin redirect -> closes hop 0 handles, starts hop 1.
      .then(workerReceiveAndInspectHeaders(1, 2, LocTarget(ORIGIN_API_HTTPS)))
      .expect(reqState.get(1).phase == WSessionOpen and reqState.get(1).redirects == 1 and allInvariants)
      .then(workerOpenHop(1))
      .then(workerGuardAndSend(1))
      .then(workerReceiveAndInspectHeaders(1, 2, LocNone))
      .then(workerReadChunk(1, 2, true))
      .then(pollDrainOne)
      .then(workerReadChunk(1, 2, true))
      .then(workerFinishStream(1))
      .then(pollDrainOne)
      .then(pollDrainOne)
      .then(pollDrainOne)
      .expect(
        deliveredProgress.get(1) == List(2, 4, 4)
        and deliveredTerminal.get(1) == List(TermSuccess({ status: 200, bodyBytes: 4 }))
        and networkTransmissions.size() == 2
        and allInvariants
      )

  /// Fail-closed policy denial on disallowed initial origin, scheme-downgrade
  /// redirect (`https://api:443` -> `http://api:80`), and port-mismatch redirect
  /// (`https://api:443` -> `https://api:8443`): zero disallowed transmissions.
  run disallowedInitialAndRedirectDowngradeTest =
    init
      // Request 1: disallowed third-party origin fails closed pre-flight.
      .then(startHttpRequest(
        1,
        UrlValid(ORIGIN_EVIL_HTTPS),
        HeadersValid({ count: 1, bytes: 2, hasCredentials: true }),
        false
      ))
      .expect(
        deliveredTerminal.get(1) == List(TermPolicyDenied)
        and networkTransmissions.size() == 0
        and winhttpHandles.keys().size() == 0
        and allInvariants
      )
      // Request 2: allowed origin redirects to HTTP scheme downgrade -> denied.
      .then(startHttpRequest(
        2,
        UrlValid(ORIGIN_API_HTTPS),
        HeadersValid({ count: 1, bytes: 2, hasCredentials: true }),
        false
      ))
      .then(workerOpenSession(2))
      .then(workerOpenHop(2))
      .then(workerGuardAndSend(2))
      .then(workerReceiveAndInspectHeaders(2, 2, LocTarget(ORIGIN_API_HTTP)))
      .then(pollDrainOne)
      .expect(
        deliveredTerminal.get(2) == List(TermPolicyDenied)
        and reqState.get(2).phase == WFinished
        and allInvariants
      )
      // Request 3: allowed origin redirects to alternate port 8443 -> denied.
      .then(startHttpRequest(
        3,
        UrlValid(ORIGIN_API_HTTPS),
        HeadersValid({ count: 1, bytes: 2, hasCredentials: false }),
        false
      ))
      .then(workerOpenSession(3))
      .then(workerOpenHop(3))
      .then(workerGuardAndSend(3))
      .then(workerReceiveAndInspectHeaders(3, 2, LocTarget(ORIGIN_API_ALT_PORT)))
      .then(pollDrainOne)
      .expect(
        deliveredTerminal.get(3) == List(TermPolicyDenied)
        and reqState.get(3).phase == WFinished
        and networkTransmissions.forall(tx => tx.origin == ORIGIN_API_HTTPS)
        and allInvariants
      )

  /// Cross-origin redirect to a SECOND allowed origin (`ORIGIN_OTHER_HTTPS`):
  /// host never auto-follows across origins and never leaks credentials; it
  /// returns the 302 response directly to Roc.
  run crossOriginAllowedRedirectNoCredentialLeakTest =
    init
      .then(startHttpRequest(
        1,
        UrlValid(ORIGIN_API_HTTPS),
        HeadersValid({ count: 2, bytes: 4, hasCredentials: true }),
        false
      ))
      .then(workerOpenSession(1))
      .then(workerOpenHop(1))
      .then(workerGuardAndSend(1))
      .then(workerReceiveAndInspectHeaders(1, 2, LocTarget(ORIGIN_OTHER_HTTPS)))
      .then(workerFinishStream(1))
      .then(pollDrainOne)
      .expect(
        deliveredTerminal.get(1) == List(TermSuccess({ status: 302, bodyBytes: 0 }))
        and networkTransmissions.size() == 1
        and networkTransmissions.forall(tx => tx.origin == ORIGIN_API_HTTPS)
        and allInvariants
      )

  /// Ceiling enforcement across redirects (`MAX_REDIRECTS`), oversized response
  /// headers (`MAX_RESP_HEADER_BYTES`), and mid-stream body overflow (`MAX_BODY_BYTES`):
  /// every ceiling breach terminates with `TermError` and never delivers truncated success.
  run ceilingsRejectWithoutTruncatedSuccessTest =
    init
      // Request 1: exceeds MAX_REDIRECTS = 2 on the 3rd redirect.
      .then(startHttpRequest(
        1,
        UrlValid(ORIGIN_API_HTTPS),
        HeadersValid({ count: 1, bytes: 2, hasCredentials: false }),
        false
      ))
      .then(workerOpenSession(1))
      .then(workerOpenHop(1))
      .then(workerGuardAndSend(1))
      .then(workerReceiveAndInspectHeaders(1, 2, LocTarget(ORIGIN_API_HTTPS)))
      .then(workerOpenHop(1))
      .then(workerGuardAndSend(1))
      .then(workerReceiveAndInspectHeaders(1, 2, LocTarget(ORIGIN_API_HTTPS)))
      .then(workerOpenHop(1))
      .then(workerGuardAndSend(1))
      .then(workerReceiveAndInspectHeaders(1, 2, LocTarget(ORIGIN_API_HTTPS)))
      .then(pollDrainOne)
      .expect(
        deliveredTerminal.get(1) == List(TermError)
        and reqState.get(1).exceededCeiling
        and allInvariants
      )
      // Request 2: oversized response headers (> MAX_RESP_HEADER_BYTES = 4).
      .then(startHttpRequest(
        2,
        UrlValid(ORIGIN_API_HTTPS),
        HeadersValid({ count: 1, bytes: 2, hasCredentials: false }),
        false
      ))
      .then(workerOpenSession(2))
      .then(workerOpenHop(2))
      .then(workerGuardAndSend(2))
      .then(workerReceiveAndInspectHeaders(2, 5, LocNone))
      .then(pollDrainOne)
      .expect(
        deliveredTerminal.get(2) == List(TermError)
        and reqState.get(2).exceededCeiling
        and allInvariants
      )
      // Request 3: streams 3 bytes (progress delivered), then next 2-byte chunk
      // breaches MAX_BODY_BYTES = 4 -> TermError, never truncated success.
      .then(startHttpRequest(
        3,
        UrlValid(ORIGIN_API_HTTPS),
        HeadersValid({ count: 1, bytes: 2, hasCredentials: false }),
        true
      ))
      .then(workerOpenSession(3))
      .then(workerOpenHop(3))
      .then(workerGuardAndSend(3))
      .then(workerReceiveAndInspectHeaders(3, 2, LocNone))
      .then(workerReadChunk(3, 3, true))
      .then(pollDrainOne)
      .then(workerReadChunk(3, 2, true))
      .then(pollDrainOne)
      .expect(
        deliveredProgress.get(3) == List(3)
        and deliveredTerminal.get(3) == List(TermError)
        and reqState.get(3).exceededCeiling
        and allInvariants
      )

  /// All three `Stop::cancel` vs WinHTTP handle lifetime races:
  /// (1) cancel while `HRequest` is guarded (`WSent`),
  /// (2) cancel before `Guarded::new` (`WConnecting`),
  /// (3) worker unguards & buffers completion before cancel arrives ahead of `poll`.
  run stopCancelHandleRacesTest =
    init
      // Case 1: cancel closes guarded request handle; worker unguard is a no-op.
      .then(startHttpRequest(
        1,
        UrlValid(ORIGIN_API_HTTPS),
        HeadersValid({ count: 1, bytes: 2, hasCredentials: false }),
        true
      ))
      .then(workerOpenSession(1))
      .then(workerOpenHop(1))
      .then(workerGuardAndSend(1))
      .then(cancelRequest(1))
      .expect(stopGuardedHandle.get(1) == NO_HANDLE and allInvariants)
      .then(workerReceiveAndInspectHeaders(1, 2, LocNone))
      .expect(reqState.get(1).phase == WFinished and deliveredTerminal.get(1) == List() and allInvariants)
      // Case 2: cancel before Guarded::new -> Guarded::new closes handle once, 0 tx.
      .then(startHttpRequest(
        2,
        UrlValid(ORIGIN_API_HTTPS),
        HeadersValid({ count: 1, bytes: 2, hasCredentials: false }),
        false
      ))
      .then(workerOpenSession(2))
      .then(workerOpenHop(2))
      .then(cancelRequest(2))
      .then(workerGuardAndSend(2))
      .expect(
        reqState.get(2).phase == WFinished
        and networkTransmissions.forall(tx => tx.reqId != 2)
        and allInvariants
      )
      // Case 3: worker emits progress and completes, then cancel arrives before poll.
      .then(startHttpRequest(
        3,
        UrlValid(ORIGIN_API_HTTPS),
        HeadersValid({ count: 1, bytes: 2, hasCredentials: false }),
        true
      ))
      .then(workerOpenSession(3))
      .then(workerOpenHop(3))
      .then(workerGuardAndSend(3))
      .then(workerReceiveAndInspectHeaders(3, 2, LocNone))
      .then(workerReadChunk(3, 2, true))
      .then(workerFinishStream(3))
      .then(cancelRequest(3))
      .then(pollDrainOne)
      .then(pollDrainOne)
      .then(pollDrainOne)
      .expect(
        deliveredProgress.get(3) == List()
        and deliveredTerminal.get(3) == List()
        and not(progressAfterTerminalOrCancel)
        and not(terminalAfterCancel)
        and allInvariants
      )

  /// Timeout vs worker completion race: worker buffers progress + `TermSuccess`,
  /// then `pollExpireTimeout` fires before draining `completedQueue` -> delivers
  /// a single `TermTimeout` and suppresses the stale buffered progress & success.
  run timeoutVsWorkerCompletionRaceTest =
    init
      .then(startHttpRequest(
        1,
        UrlValid(ORIGIN_API_HTTPS),
        HeadersValid({ count: 1, bytes: 2, hasCredentials: false }),
        true
      ))
      .then(workerOpenSession(1))
      .then(workerOpenHop(1))
      .then(workerGuardAndSend(1))
      .then(workerReceiveAndInspectHeaders(1, 2, LocNone))
      .then(workerReadChunk(1, 2, true))
      .then(workerFinishStream(1))
      .then(pollExpireTimeout(1))
      .then(pollDrainOne)
      .then(pollDrainOne)
      .then(pollDrainOne)
      .expect(
        deliveredTerminal.get(1) == List(TermTimeout)
        and deliveredProgress.get(1) == List()
        and not(progressAfterTerminalOrCancel)
        and allInvariants
      )
}
