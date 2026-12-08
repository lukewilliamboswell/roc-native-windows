; Run with the dev variant, which grants the local test server:
;   roc ../../cli/windows.roc -- test --config dev --specs tests/dev
; Recorded against tools/local_server.py with
;   roc ../../cli/windows.roc -- record-fixtures --config dev tests/dev/reuse.scm
(test "one connection answers two requests, then disconnect drops it"
  (setup
    (window-size 900 900)
    (tcp-fixture "127.0.0.1" 47700 "tests/fixtures/reuse.tcp"))
  (steps
    (expect-checked (toggle-switch "Local test server (127.0.0.1:47700, no TLS)") true)
    (click (button "Connect"))
    (await-work)
    (expect-visible (text "Connected to 127.0.0.1:47700 without TLS."))
    (click (button "Send HEAD"))
    (await-work)
    (expect-visible (text "HTTP/1.1 200 OK: request 1 on this connection."))
    (expect-visible (text "X-Path: /"))
    (fill (text-field "Path") "/second")
    (click (button "Send HEAD"))
    (await-work)
    (expect-visible (text "HTTP/1.1 200 OK: request 2 on this connection."))
    (expect-visible (text "X-Path: /second"))
    (click (button "Disconnect"))
    (expect-visible (text "Disconnected. Dropping the connection closed it."))
    (expect-disabled (button "Send HEAD") true)))
