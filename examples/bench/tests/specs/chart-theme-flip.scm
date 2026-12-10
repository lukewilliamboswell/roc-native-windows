(test "chart-theme-flip"
  (setup (local-storage "bench-scenario" "chart-theme-flip") (local-storage "bench-size" "6"))
  (steps
    (await-work)
    (click (button "Switch appearance"))
    (await-work)
    (click (button "Switch appearance"))
    (await-work)))
