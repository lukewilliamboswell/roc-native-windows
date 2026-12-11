(test "chart-export-png-2x"
  (setup (local-storage "bench-scenario" "chart-export-png-2x") (local-storage "bench-size" "500"))
  (steps
    (await-work)
    (click (button "Export PNG 2x"))
    (await-work)
    (expect-text (test-id "bench-export-status") "png-ok")))
