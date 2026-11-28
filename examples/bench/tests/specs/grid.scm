(test "grid"
  (setup (local-storage "bench-scenario" "grid") (local-storage "bench-size" "4"))
  (steps
    (expect-cell-text (data-grid "Cells") 1 "revision" "0")
    (click (button "Change one"))
    (expect-cell-text (data-grid "Cells") 1 "revision" "1")
    (click (button "Change tenth"))
    (click (button "Change all"))
    (expect-cell-text (data-grid "Cells") 1 "double" "6")
    (expect-cell-text (data-grid "Cells") 4 "parity" "odd")
    (click (button "Reorder"))
    (expect-cell-text (data-grid "Cells") 1 "item" "Item 3: 1")
    (click (button "Filter"))
    (expect-cell-text (data-grid "Cells") 1 "item" "Item 2: 1")))
