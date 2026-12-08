(test "a task runs a program to its end and reads another's lines"
  (setup
    (live-effects cmd))
  (steps
    (click (button "Run"))
    (await-work)
    (expect-visible (text "Exited 7 saying ran; lines one, two; waited 0"))))

(test "a program no fixture simulates is unavailable"
  (steps
    (click (button "Run"))
    (await-work)
    (expect-visible (text "Unavailable(160)"))))
