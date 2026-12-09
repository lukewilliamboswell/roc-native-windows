"""A loopback HTTP/1.1 server for the TCP example's dev build.

Run it, then record the example's fixtures against it:

    python tools/local_server.py
    roc ../../cli/windows.roc -- record-fixtures --config dev tests/dev/reuse.scm

It listens only on 127.0.0.1:47700, keeps connections open between
requests, answers HEAD for any path, and answers `GET /long` with a long
text response sent a line at a time, then closes. Its answers carry no
date or version, so a recording is the same every time.
"""

import socketserver
import sys
import time
from http.server import BaseHTTPRequestHandler

PORT = 47700
LONG_LINES = 40


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def send_response(self, code, message=None):
        # No Server or Date header, so recordings do not change.
        self.send_response_only(code, message)

    def log_message(self, format, *args):
        sys.stderr.write("%s\n" % (format % args))

    def head_for(self, path):
        body = ("You asked for %s.\n" % path).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("X-Path", path)
        self.end_headers()
        return body

    def do_HEAD(self):
        self.head_for(self.path)

    def do_GET(self):
        if self.path != "/long":
            self.wfile.write(self.head_for(self.path))
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.flush()
        for n in range(1, LONG_LINES + 1):
            self.wfile.write(("Line %d of %d\r\n" % (n, LONG_LINES)).encode())
            self.wfile.flush()
            time.sleep(0.05)
        self.close_connection = True


class Server(socketserver.ThreadingMixIn, socketserver.TCPServer):
    allow_reuse_address = True
    daemon_threads = True


if __name__ == "__main__":
    with Server(("127.0.0.1", PORT), Handler) as server:
        print("Listening on 127.0.0.1:%d. Press Ctrl+C to stop." % PORT)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
