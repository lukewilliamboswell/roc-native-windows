// -*- mode: Bluespec; -*-

/**
 * Formal model of the TCP grant: the crate `host-policy`
 * (`host/crates/host-policy/src/tcp.rs`, `Policy`, `Endpoint`, `Host`,
 * `Target`). One model, one crate. Its shell is `host/src/effects/tcp/mod.rs`
 * (`connect`), which runs the check before it resolves a name, opens a
 * socket, takes a handle slot or asks a spec's simulation.
 *
 * It checks:
 * - The three grant forms, narrowest first: `Exact({ host: host, port: port })`,
 *   `AnyHostOn(port)`, `AnyEndpoint`. Each admits what it names and
 *   nothing more, whatever the order of the list.
 * - The check is on the name as written, after normalisation (case, one
 *   trailing dot, the IPv6 bracket form): written variants of one host
 *   meet in one canonical form, and `localhost` is only itself: it admits
 *   neither loopback address, and the host resolves it to loopback without
 *   asking DNS.
 * - The order of a connect: caller context, then policy, then (only if
 *   admitted) a slot, a name lookup, a socket or the simulation. A denial
 *   touches none of them.
 *
 * Domains are small: two DNS names, the two loopback addresses and
 * `localhost`, each written in two or three ways, and two ports.
 */
module tcp_policy {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// A canonical host (`tcp::Host`).
  type Host =
    | NameLdap
    | NameEvil
    | Localhost
    | Loop4
    | Loop6

  /// `Option<Host>`: what `Host::parse` answers.
  type Parsed =
    | NoHost
    | AHost(Host)

  /// A host as an app writes it (the text `Host::parse` canonicalises).
  type Written =
    | WLdap          // "ldap.example.com"
    | WLdapUpper     // "LDAP.Example.COM"
    | WLdapDot       // "ldap.example.com."
    | WEvil          // "evil.example.com"
    | WLocalhost     // "localhost"
    | WLocalhostDot  // "LocalHost."
    | WLoop4         // "127.0.0.1"
    | WLoop6         // "::1"
    | WLoop6Bracket  // "[::1]"
    | WGarbage       // "not a host", "127.1", "fe80::1%3": no host

  pure val WRITTEN: Set[Written] = Set(
    WLdap, WLdapUpper, WLdapDot, WEvil, WLocalhost, WLocalhostDot, WLoop4,
    WLoop6, WLoop6Bracket, WGarbage
  )

  pure val PORTS: Set[int] = Set(389, 636)

  /// `tcp::Endpoint`.
  type Endpoint =
    | Exact({ host: Host, port: int })
    | AnyHostOn(int)
    | AnyEndpoint

  /// The grant the app sealed at startup. Fixed for the run; each run of
  /// the simulator picks one (`grantChoice`).
  pure val GRANTS: Set[Set[Endpoint]] = Set(
    Set(),
    Set(Exact({ host: NameLdap, port: 636 })),
    Set(Exact({ host: Localhost, port: 389 }), Exact({ host: Loop6, port: 636 })),
    Set(AnyHostOn(636)),
    Set(AnyHostOn(389), Exact({ host: NameEvil, port: 636 })),
    Set(AnyEndpoint)
  )

  /// Where the call came from (`context::Context`); only a task may connect.
  type Caller =
    | Task
    | Page
    | Preparation

  /// A connect's answer and progress.
  type Phase =
    | Fresh
    | WrongContext
    | NotPermitted
    | Admitted
    | Resolved
    | Connected

  pure val ATTEMPTS: Set[int] = Set(1, 2, 3)

  type Attempt = {
    caller: Caller,
    written: Written,
    port: int,
    phase: Phase,
    // Ghosts: what the attempt touched.
    slot: bool,
    lookedUp: bool,
    dnsAsked: bool,
    socket: bool,
    simulated: bool,
  }

  // =========================================================================
  // 2. State Variables
  // =========================================================================

  /// `Grants::tcp()`, sealed before any connect.
  var grant: Set[Endpoint]
  var attempts: int -> Attempt

  // =========================================================================
  // 3. Pure Helpers
  // =========================================================================

  /// `Host::parse`. `None` for text that is not a host.
  pure def canonical(w: Written): Parsed = match w {
    | WLdap => AHost(NameLdap)
    | WLdapUpper => AHost(NameLdap)
    | WLdapDot => AHost(NameLdap)
    | WEvil => AHost(NameEvil)
    | WLocalhost => AHost(Localhost)
    | WLocalhostDot => AHost(Localhost)
    | WLoop4 => AHost(Loop4)
    | WLoop6 => AHost(Loop6)
    | WLoop6Bracket => AHost(Loop6)
    | WGarbage => NoHost
  }

  /// `Endpoint::admits`.
  pure def endpointAdmits(e: Endpoint, h: Host, p: int): bool = match e {
    | Exact(x) => x.host == h and x.port == p
    | AnyHostOn(ep) => ep == p
    | AnyEndpoint => true
  }

  /// `Policy::admits` of `Target::parse(written, port)`.
  pure def admits(g: Set[Endpoint], w: Written, p: int): bool =
    match canonical(w) {
      | AHost(h) => g.exists(e => endpointAdmits(e, h, p))
      | NoHost => false
    }

  pure val fresh: Attempt = {
    caller: Task, written: WGarbage, port: 389, phase: Fresh,
    slot: false, lookedUp: false, dnsAsked: false, socket: false, simulated: false,
  }

  // =========================================================================
  // 4. Actions
  // =========================================================================

  action init: bool = all {
    nondet g = GRANTS.oneOf()
    grant' = g,
    attempts' = ATTEMPTS.mapBy(_ => fresh),
  }

  /// `roc_tcp_connect`: the context check, then the policy check, both
  /// before anything else.
  action connect(a: int, c: Caller, w: Written, p: int): bool = all {
    attempts.get(a).phase == Fresh,
    val phase =
      if (c != Task) WrongContext
      else if (admits(grant, w, p)) Admitted
      else NotPermitted
    // An admitted connect takes its slot at once (`TooManyConnections`
    // otherwise, not modelled); a refused one takes nothing.
    attempts' = attempts.set(a, { ...fresh, caller: c, written: w, port: p, phase: phase, slot: phase == Admitted }),
    grant' = grant,
  }

  /// Resolve the canonical name: `localhost` and addresses without DNS.
  action resolve(a: int): bool = all {
    attempts.get(a).phase == Admitted,
    val h = canonical(attempts.get(a).written)
    attempts' = attempts.set(a, { ...attempts.get(a),
      phase: Resolved,
      lookedUp: true,
      dnsAsked: h == AHost(NameLdap) or h == AHost(NameEvil),
    }),
    grant' = grant,
  }

  /// Open a socket and connect it, or (in a spec) ask the simulation.
  action open(a: int, simulated: bool): bool = all {
    attempts.get(a).phase == Resolved,
    attempts' = attempts.set(a, { ...attempts.get(a),
      phase: Connected,
      socket: not(simulated),
      simulated: simulated,
    }),
    grant' = grant,
  }

  action step: bool = any {
    nondet a = ATTEMPTS.oneOf()
    nondet c = Set(Task, Page, Preparation).oneOf()
    nondet w = WRITTEN.oneOf()
    nondet p = PORTS.oneOf()
    connect(a, c, w, p),
    nondet a = ATTEMPTS.oneOf()
    resolve(a),
    nondet a = ATTEMPTS.oneOf()
    nondet s = Set(true, false).oneOf()
    open(a, s),
  }

  // =========================================================================
  // 5. Safety Invariants
  // =========================================================================

  pure def touched(t: Attempt): bool = t.slot or t.lookedUp or t.socket or t.simulated

  /// Anything touched was admitted by the sealed grant, on the name as
  /// written, from a task.
  val invAdmittedOnlyIfGranted: bool = ATTEMPTS.forall(a =>
    val t = attempts.get(a)
    touched(t) implies (t.caller == Task and admits(grant, t.written, t.port))
  )

  /// A refused connect (wrong context or not permitted) took no slot,
  /// resolved no name, opened no socket and asked no simulation.
  val invDenialTouchesNothing: bool = ATTEMPTS.forall(a =>
    val t = attempts.get(a)
    (t.phase == WrongContext or t.phase == NotPermitted) implies not(touched(t))
  )

  /// The context is checked before the policy: a page or a preparation
  /// never gets `NotPermitted`, and never gets past the check.
  val invContextFirst: bool = ATTEMPTS.forall(a =>
    val t = attempts.get(a)
    (t.phase != Fresh and t.caller != Task) implies t.phase == WrongContext
  )

  /// The decision is the policy's verdict on the canonical name: written
  /// variants of one host get one answer, and text that is no host is
  /// refused.
  val invNameAsWritten: bool = ATTEMPTS.forall(a =>
    val t = attempts.get(a)
    (t.caller == Task and t.phase != Fresh) implies (
      (t.phase == NotPermitted) == not(admits(grant, t.written, t.port))
    )
  )

  /// Normalisation meets every written form of a host in one form, and
  /// garbage in none.
  val invCanonicalForms: bool = and {
    canonical(WLdapUpper) == canonical(WLdap),
    canonical(WLdapDot) == canonical(WLdap),
    canonical(WLocalhostDot) == canonical(WLocalhost),
    canonical(WLoop6Bracket) == canonical(WLoop6),
    canonical(WGarbage) == NoHost,
  }

  /// `localhost` is only itself: no grant of a loopback address admits it,
  /// none of `localhost` admits an address, and it is never asked of DNS.
  val invLocalhostIsOnlyItself: bool = and {
    PORTS.forall(p =>
      not(admits(Set(Exact({ host: Loop4, port: p }), Exact({ host: Loop6, port: p })), WLocalhost, p))
      and not(admits(Set(Exact({ host: Localhost, port: p })), WLoop4, p))
      and not(admits(Set(Exact({ host: Localhost, port: p })), WLoop6, p))
    ),
    ATTEMPTS.forall(a =>
      val t = attempts.get(a)
      canonical(t.written) == AHost(Localhost) implies not(t.dnsAsked)
    ),
  }

  /// Each form admits exactly what it names.
  val invFormsAdmitWhatTheyName: bool = WRITTEN.forall(w => PORTS.forall(p =>
    match canonical(w) {
      | NoHost => GRANTS.forall(g => not(admits(g, w, p)))
      | AHost(h) => and {
          admits(Set(AnyEndpoint), w, p),
          admits(Set(AnyHostOn(p)), w, p),
          PORTS.forall(q => q != p implies not(admits(Set(AnyHostOn(q)), w, p))),
          admits(Set(Exact({ host: h, port: p })), w, p),
          PORTS.forall(q => q != p implies not(admits(Set(Exact({ host: h, port: q })), w, p))),
          admits(Set(), w, p) == false,
        }
    }
  ))

  val allInvariants: bool = and {
    invAdmittedOnlyIfGranted,
    invDenialTouchesNothing,
    invContextFirst,
    invNameAsWritten,
    invCanonicalForms,
    invLocalhostIsOnlyItself,
    invFormsAdmitWhatTheyName,
  }

  // =========================================================================
  // 6. Witness Tests
  // =========================================================================

  run exactAdmitsOnlyItsHostAndPortTest =
    all { grant' = Set(Exact({ host: NameLdap, port: 636 })), attempts' = ATTEMPTS.mapBy(_ => fresh) }
      .then(connect(1, Task, WLdapUpper, 636))
      .then(connect(2, Task, WLdap, 389))
      .then(connect(3, Task, WEvil, 636))
      .expect(and {
        attempts.get(1).phase == Admitted,
        attempts.get(2).phase == NotPermitted,
        attempts.get(3).phase == NotPermitted,
        allInvariants,
      })

  run denialTouchesNothingTest =
    all { grant' = Set(), attempts' = ATTEMPTS.mapBy(_ => fresh) }
      .then(connect(1, Task, WLoop4, 389))
      .expect(attempts.get(1).phase == NotPermitted and not(touched(attempts.get(1))) and allInvariants)

  run pageGetsWrongContextTest =
    all { grant' = Set(AnyEndpoint), attempts' = ATTEMPTS.mapBy(_ => fresh) }
      .then(connect(1, Page, WLdap, 636))
      .then(connect(2, Preparation, WLdap, 636))
      .expect(attempts.get(1).phase == WrongContext and attempts.get(2).phase == WrongContext and allInvariants)

  run localhostResolvesWithoutDnsTest =
    all { grant' = Set(Exact({ host: Localhost, port: 389 })), attempts' = ATTEMPTS.mapBy(_ => fresh) }
      .then(connect(1, Task, WLocalhostDot, 389))
      .then(resolve(1))
      .then(open(1, false))
      .then(connect(2, Task, WLoop4, 389))
      .expect(and {
        attempts.get(1).phase == Connected,
        not(attempts.get(1).dnsAsked),
        attempts.get(2).phase == NotPermitted,
        allInvariants,
      })

  run anyHostOnAdmitsEveryHostOnItsPortTest =
    all { grant' = Set(AnyHostOn(636)), attempts' = ATTEMPTS.mapBy(_ => fresh) }
      .then(connect(1, Task, WEvil, 636))
      .then(resolve(1))
      .then(open(1, true))
      .then(connect(2, Task, WEvil, 389))
      .expect(and {
        attempts.get(1).simulated,
        not(attempts.get(1).socket),
        attempts.get(2).phase == NotPermitted,
        allInvariants,
      })
}
