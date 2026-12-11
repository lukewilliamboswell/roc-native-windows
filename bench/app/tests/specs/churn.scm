(test "churn"
  (setup (local-storage "bench-scenario" "churn") (local-storage "bench-size" "6"))
  (steps
    (expect-visible (text "Item 5: 0"))
    (click (button "Toggle"))
    (expect-visible (text "Rows hidden"))
    (expect-absent (text "Item 5: 0"))
    (click (button "Toggle"))
    (expect-visible (text "Item 5: 0"))
    (click (button "Reorder"))
    (click (button "Filter"))
    (expect-absent (text "Item 5: 0"))
    (click (button "Change one"))
    (expect-visible (text "Item 0: 1"))))
