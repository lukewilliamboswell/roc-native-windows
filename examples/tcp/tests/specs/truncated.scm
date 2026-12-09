; Release build: a TLS server that drops the connection mid-response.
(test "a server that cuts a response short takes the connection with it"
  (setup
    (window-size 900 900)
    (tcp-fixture "example.com" 443 "tests/fixtures/example-truncated.tcp"))
  (steps
    (click (button "Connect"))
    (await-work)
    (expect-visible (text "Connected to example.com:443 over TLS."))
    (click (button "Send HEAD"))
    (await-work)
    (expect-visible (text "The server ended the TLS stream without close_notify, so the response may be cut short."))
    (expect-visible (text "Not connected."))))
