; Release build: the grant admits a host name on port 443, so anything
; else is refused before any lookup or socket, with no fixture needed.
(test "a host the grant does not admit is refused before any connect"
  (setup (window-size 900 900))
  (steps
    (fill (text-field "Host") "example.com:8443")
    (click (button "Connect"))
    (await-work)
    (expect-visible (text "This app may not connect there. It may reach a host name on port 443."))))
