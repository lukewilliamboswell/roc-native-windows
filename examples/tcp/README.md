# Talk to a server over TCP

Run `roc run windows dev` from this directory on Windows.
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

Use these commands from the app directory with the installed Windows tool.

```sh
roc run windows test --check
roc run windows test
roc run windows test --config dev --specs tests/dev
roc run windows package --target x64mingw --format zip
```

Use `roc run windows dev` for the dev variant with the local server.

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
roc run windows record-fixtures --config dev tests/dev/reuse.scm
roc run windows record-fixtures --config dev tests/dev/stream.scm
```

`tests/live/badssl.scm` contacts badssl.com and example.com. Keep it out
of CI. To run it locally, use `roc run windows test --specs tests/live`.
