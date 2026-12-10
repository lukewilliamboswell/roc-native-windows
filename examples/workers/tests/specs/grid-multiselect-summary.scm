(test "switch to MultiRow enterprise grid with sticky summary totals and row selection"
  (setup (window-size 820 680))
  (steps
    (click (button "Analytics & Multi-select"))
    (expect-visible (test-id "enterprise-stock-grid"))
    (expect-text (test-id "picked-summary") "0 row(s) selected")
    (click (button "Select all rows"))
    (expect-text (test-id "picked-summary") "4 row(s) selected")
    (click (button "Clear selection"))
    (expect-text (test-id "picked-summary") "0 row(s) selected")))
