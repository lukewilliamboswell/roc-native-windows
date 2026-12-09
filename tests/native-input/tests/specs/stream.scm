(test "a streaming task's paced updates arrive one turn each, in order, then the end"
  (steps
    (expect-visible (text "No tick after 0 updates, unasked"))
    (click (button "Tick 3"))
    (await-work)
    ; The click's turn, then one turn for each of the three updates and
    ; one for the end.
    (expect-work (roc-turn = 5))
    (expect-visible (text "Tick 3 after 3 updates, ended"))))
