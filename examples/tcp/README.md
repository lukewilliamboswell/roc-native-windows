# Talk to a server over TCP

`Win.Tcp` from worker tasks, speaking HTTP/1.1 by hand to any HTTPS server:

- **Connect** opens the connection with `connect_tls!`, encrypted and verified from the first byte, and the task answers it. The page keeps the `Connection` in its state.
- **Send HEAD** sends that connection with the request. The task writes `HEAD path`, reads the response's head a line at a time with `lines()`, and answers the connection back with it, so the next request goes on the same connection. The status says how many requests it has carried.
- **Disconnect** drops the connection from the page's state, which closes it.
- **Stream GET** is a streaming task with a connection of its own: it sends `GET path` and sends each line of the response to the page as it is read, with `connection.lines().map(|line| ...)`. Stop ends the job, which closes its connection.

Every typed failure, from a certificate for another name to a TLS stream cut short, has a message of its own.

The app grants `AnyHostOn(443)`: any host, on the HTTPS port. A dev build also grants `Exact("127.0.0.1", 47700)`, a loopback test server it talks to without TLS. Both come from the committed `config/<variant>/server.txt`, which `src/Server.roc` reads at compile time.

- `src/main.roc` holds the tasks and the page. `src/TcpStyle.roc` holds the appearance: Fluent's neutral greys with the Windows accent, in light or dark mode.
- `config/release/` and `config/dev/` are the two build variants.
- `tools/local_server.py` is the dev build's loopback test server.
- `tests/specs/` runs on the release build, `tests/dev/` on the dev build, and `tests/live/` against real servers. `tests/fixtures/` holds the connection fixtures.

Run the checks and the specs from the app directory, and package it as a ZIP:

```sh
roc windows.roc -- test --check
roc windows.roc -- test
roc windows.roc -- test --config dev --specs tests/dev
roc windows.roc -- package --target x64mingw --format zip
```

From the platform checkout, substitute `../../cli/windows.roc` for `windows.roc`. `roc windows.roc -- dev` uses the dev variant, with the local test server.

## Specs and fixtures

No socket opens in `tests/specs/` or `tests/dev/`: each `tcp-fixture` scripts what its endpoint says. The grant still applies first, so `not-permitted.scm` is refused without a fixture.

- `tests/dev/reuse.scm` opens one connection, sends two requests on it, and disconnects; `stream.scm` streams a 40-line response. Their fixtures were recorded from `tools/local_server.py`. Start it with Python 3, then record:

  ```sh
  python tools/local_server.py
  roc windows.roc -- record-fixtures --config dev tests/dev/reuse.scm
  roc windows.roc -- record-fixtures --config dev tests/dev/stream.scm
  ```

  The server sends no date or version, so a recording comes out the same each time.
- `tests/specs/tls.scm` and `truncated.scm` show the failures a loopback server cannot produce, an expired certificate or a TLS stream cut short, from fixtures written by hand.
- `tests/live/badssl.scm` connects to badssl.com and example.com for real. Run it only on your own machine, never in CI:

  ```sh
  roc windows.roc -- test --specs tests/live
  ```
