; Live only, and only on a developer's machine: it reaches badssl.com.
;   roc ../../cli/windows.roc -- test --specs tests/live
; untrusted-root.badssl.com is left out: Windows' chain engine can take
; over 15 seconds to give up on an unknown root there (curl with SChannel
; does too), so tests/specs/tls.scm covers that message from a fixture.
(test "real certificate failures each say why, and a real connection is reused"
  (setup
    (window-size 900 900)
    (live-effects tcp))
  (steps
    (fill (text-field "Host") "expired.badssl.com")
    (click (button "Connect"))
    (await-work)
    (expect-visible (text "The server's certificate has expired, or is not valid yet."))
    (fill (text-field "Host") "wrong.host.badssl.com")
    (click (button "Connect"))
    (await-work)
    (expect-visible (text "The server's certificate is for another name."))
    (fill (text-field "Host") "example.com")
    (click (button "Connect"))
    (await-work)
    (expect-visible (text "Connected to example.com:443 over TLS."))
    (click (button "Send HEAD"))
    (await-work)
    (expect-visible (text "HTTP/1.1 200 OK: request 1 on this connection."))
    (click (button "Send HEAD"))
    (await-work)
    (expect-visible (text "HTTP/1.1 200 OK: request 2 on this connection."))))
