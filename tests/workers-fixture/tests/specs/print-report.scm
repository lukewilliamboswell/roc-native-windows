(test "reconcile sends completion notification and Print Report prints multi-page Stock Counts"
  (setup (window-size 820 680))
  (steps
    (click (button "Reconcile"))
    (await-work)
    (expect-toast "reconcile" "Reconciliation complete")
    (stub-print ok 1)
    (click (button "Print Report"))
    (expect-printed "Stock Counts Report" 2 1)
    (expect-print-pixel 1 0 0 "#FFFFFF")
    (expect-visible (text "Printed Stock Counts Report (2 pages, 1 copy)."))
    (stub-print cancelled)
    (click (button "Print Report"))
    (expect-visible (text "Print report cancelled."))))
