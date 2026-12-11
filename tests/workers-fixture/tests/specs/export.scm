(test "export the submitted counts to a CSV file a worker job writes"
  (steps
    (click (button "Export CSV"))
    (await-work)
    (expect-visible (text "Exported stock-counts.csv: 40 bytes."))
    (begin-cell (data-grid "Stock counts") 1 "counted")
    (fill-cell (data-grid "Stock counts") "1000")
    (commit-cell (data-grid "Stock counts"))
    (click (button "Export CSV"))
    (await-work)
    (expect-visible (text "Exported stock-counts.csv: 43 bytes."))))
