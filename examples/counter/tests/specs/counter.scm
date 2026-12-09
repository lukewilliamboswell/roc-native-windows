(test "counter increments, decrements and resets"
  (setup (window-size 420 236))
  (steps
    (expect-visible (text "Count: 0"))
    (click (button "Increase"))
    (click (button "Increase"))
    (expect-visible (text "Count: 2"))
    (click (button "Decrease"))
    (expect-visible (text "Count: 1"))
    (click (button "Decrease"))
    (click (button "Decrease"))
    (expect-visible (text "Count: -1"))
    (click (button "Reset"))
    (expect-visible (text "Count: 0"))))
