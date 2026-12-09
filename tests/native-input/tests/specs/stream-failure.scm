(test "a stream that fails part way keeps the updates before the failure"
  (steps
    (click (button "Tick 5"))
    (await-work)
    (expect-visible (text "Tick 3 after 3 updates, failed: broke at 4"))
    (click (button "Tick 0"))
    (await-work)
    (expect-visible (text "No tick after 0 updates, not started: no ticks asked for"))))
