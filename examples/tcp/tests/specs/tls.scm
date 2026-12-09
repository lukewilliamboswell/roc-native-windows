; Release build: any host on 443, over TLS. Each connection block in the
; fixture declares a handshake's outcome, so each Connect shows its own
; message.
(test "each failed connect says why"
  (setup
    (window-size 900 900)
    (tcp-fixture "example.com" 443 "tests/fixtures/example-failures.tcp"))
  (steps
    (click (button "Connect"))
    (await-work)
    (expect-visible (text "The server's certificate has expired, or is not valid yet."))
    (click (button "Connect"))
    (await-work)
    (expect-visible (text "The server's certificate does not lead to an authority Windows trusts."))
    (click (button "Connect"))
    (await-work)
    (expect-visible (text "The server's certificate is for another name."))
    (click (button "Connect"))
    (await-work)
    (expect-visible (text "The server refused the connection: nothing listens on that port."))
    (expect-disabled (button "Send HEAD") true)))
