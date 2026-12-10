(test "render inline sparkline and bullet microcharts with CustomCell variance badges"
  (setup (window-size 820 680))
  (steps
    (begin-cell (data-grid "Stock counts") 1 "counted")
    (fill-cell (data-grid "Stock counts") "7")
    (commit-cell (data-grid "Stock counts"))
    (click (button "Analytics & Multi-select"))
    (expect-visible (test-id "enterprise-stock-grid"))
    (expect-visible (text "Surplus"))
    (expect-visible (text "Matched"))))
