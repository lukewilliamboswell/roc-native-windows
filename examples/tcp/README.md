# Talk to a server over TCP

Run `blueprint run example -- tcp` from the repository root on Windows.
The app starts with `example.com` and uses `pf.Tcp` in worker tasks to send
HTTP/1.1 requests.

1. Choose **Connect**. The worker calls `Tcp.connect_tls!` with a 15-second
   budget for lookup, connection and the TLS handshake. The page keeps the
   connection after the worker finishes.
2. Choose **Send HEAD** twice. The task takes the page's connection for
   each request, reads up to 200 status and header lines and returns the
   connection on success. The counter shows how many requests it has carried.
   If the server closes it or the request fails, reconnect.
3. **Disconnect** drops the connection and closes it. **Stream GET** opens
   a separate connection. Its worker sends each line to the page as it
   arrives. Choose **Stop** to end the job and close that connection.

The app declares `Grants.workers` and `Grants.tcp`. Both variants grant
`AnyHostOn(443)` for HTTPS. The dev variant also grants
`Exact("127.0.0.1", 47700)` for the loopback test server without TLS.
`src/Server.roc` reads `config/release/server.txt` or `config/dev/server.txt`
at compile time. See `src/main.roc` for task definitions, error messages
and the view, and `src/TcpStyle.roc` for the appearance settings.

## Test and package

Run these commands from the app directory in the platform checkout. In a
standalone app, replace `../../cli/windows.roc` with `windows.roc`.

```sh
roc ../../cli/windows.roc -- test --check
roc ../../cli/windows.roc -- test
roc ../../cli/windows.roc -- test --config dev --specs tests/dev
roc ../../cli/windows.roc -- package --target x64mingw --format zip
```

Use `roc ../../cli/windows.roc -- dev` for the dev variant with the local server.

## Specs and fixtures

The release and dev specs use `tcp-fixture` to replay responses without
opening sockets. The runner checks the grant first, so
`tests/specs/not-permitted.scm` needs no fixture. The hand-written fixtures
for `tls.scm` and `truncated.scm` simulate an expired certificate and a TLS
stream cut short.

To record the local fixtures again, start `python tools/local_server.py`
in one terminal. The server omits the date and version so repeated
recordings match. In another terminal, run the following commands to
record two requests on one connection and a 40-line response.

```sh
roc ../../cli/windows.roc -- record-fixtures --config dev tests/dev/reuse.scm
roc ../../cli/windows.roc -- record-fixtures --config dev tests/dev/stream.scm
```

`tests/live/badssl.scm` contacts badssl.com and example.com. Keep it out
of CI. To run it locally, use `roc ../../cli/windows.roc -- test --specs tests/live`.
