(test "effects"
  (setup (local-storage "bench-scenario" "effects") (local-storage "bench-size" "6"))
  (steps
    (expect-interval 1000 6)
    (tick-interval 1000)
    (expect-visible (text "Item 5: 1"))
    (click (button "Change one"))
    (expect-visible (text "Item 0: 2"))))
