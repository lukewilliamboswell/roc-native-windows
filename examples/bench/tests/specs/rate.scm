(test "rate"
  (setup (local-storage "bench-scenario" "rate") (local-storage "bench-size" "6"))
  (steps
    (expect-interval 100 1)
    (tick-interval 100)
    (expect-visible (text "Ticks: 1"))
    (tick-interval 100)
    (expect-visible (text "Ticks: 2"))
    (click (button "Change one"))
    (expect-visible (text "Item 0: 1"))))
