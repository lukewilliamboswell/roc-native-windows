(test "a program no fixture simulates is unavailable"
  (steps
    (click (button "Run"))
    (await-work)
    (expect-visible (text "Unavailable(160)"))))
