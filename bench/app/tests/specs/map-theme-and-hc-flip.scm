(test "map-theme-and-hc-flip"
  (setup (local-storage "bench-scenario" "map-theme-and-hc-flip") (local-storage "bench-size" "200"))
  (steps
    (await-work)
    (click (button "Switch appearance"))
    (await-work)
    (click (button "Toggle HC"))
    (await-work)
    (click (button "Toggle HC"))
    (click (button "Switch appearance"))
    (await-work)))
