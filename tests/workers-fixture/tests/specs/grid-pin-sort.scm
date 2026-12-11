(test "sort Stock counts by column header with pinned Product column"
  (setup (window-size 780 620))
  (steps
    (expect-cell-text (data-grid "Stock counts") 1 "item" "Paper")
    (press-column (data-grid "Stock counts") "expected")
    (expect-cell-text (data-grid "Stock counts") 1 "item" "Folders")
    (expect-cell-text (data-grid "Stock counts") 2 "item" "Paper")
    (press-column (data-grid "Stock counts") "expected")
    (expect-cell-text (data-grid "Stock counts") 1 "item" "Notebooks")
    (expect-cell-text (data-grid "Stock counts") 2 "item" "Labels")))
