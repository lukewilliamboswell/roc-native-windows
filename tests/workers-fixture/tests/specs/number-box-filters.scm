(test "filter Stock counts with RangeSlider commit-on-release and Forms controls"
  (setup (window-size 820 720))
  (steps
    (click (button "Filters & Quick Adjust"))
    (expect-visible (test-id "stock-filters-panel"))
    (expect-visible (text "Expected filter: 0–20"))
    (set-range (range-slider "Expected range") 6 12)
    (expect-range (range-slider "Expected range") 6 12)
    (expect-visible (text "Expected filter: 6–12"))
    (expect-cell-text (data-grid "Stock counts") 1 "item" "Labels")
    (expect-cell-text (data-grid "Stock counts") 2 "item" "Notebooks")))
