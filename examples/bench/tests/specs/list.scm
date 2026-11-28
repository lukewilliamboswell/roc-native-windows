(test "list"
  (setup (local-storage "bench-scenario" "list") (local-storage "bench-size" "4"))
  (steps
    (expect-list-rows (list-view "Rows") "0" "1" "2" "3")
    (click (button "Change one"))
    (click (button "Change tenth"))
    (click (button "Change all"))
    (click (button "Reorder"))
    (expect-list-rows (list-view "Rows") "3" "2" "1" "0")
    (click (button "Filter"))
    (expect-list-rows (list-view "Rows") "2" "0")))
