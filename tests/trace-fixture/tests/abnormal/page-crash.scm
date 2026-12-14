; This spec fails by design: the handler crashes the page and the app
; exits. Its capture is the trace of a run that ends in a crash.
(test "a handler that crashes ends the run"
  (setup
    (worker-pool 1))
  (steps
    (click (button "Nap"))
    (wait 200)
    (click (button "Crash page"))
    (expect-visible (text "Pressed 1"))))
