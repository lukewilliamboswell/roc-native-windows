(test "chart-selection"
  (setup (local-storage "bench-scenario" "chart-selection") (local-storage "bench-size" "500"))
  (steps
    (await-work)
    (click (button "Select second"))
    (expect-visible (text "Selected 1"))
    (click (button "Select first"))
    (expect-visible (text "Selected 0"))))
