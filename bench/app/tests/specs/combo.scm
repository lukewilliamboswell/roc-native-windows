(test "combo"
  (setup (local-storage "bench-scenario" "combo") (local-storage "bench-size" "6"))
  (steps
    (click (button "Change one"))
    (click (button "Change all"))
    (click (button "Reorder"))
    (click (button "Filter"))
    (expect-selection (combo-box "Options") "")))
