(test "depth"
  (setup (local-storage "bench-scenario" "depth") (local-storage "bench-size" "8"))
  (steps
    (expect-visible (text "Item 7: 0"))
    (click (button "Change one"))
    (expect-visible (text "Item 0: 1"))
    (click (button "Change all"))
    (expect-visible (text "Item 7: 1"))
    (click (button "Switch appearance"))
    (expect-visible (text "Item 0: 2"))))
