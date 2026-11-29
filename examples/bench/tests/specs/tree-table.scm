(test "tree-table"
  (setup (local-storage "bench-scenario" "tree-table") (local-storage "bench-size" "20"))
  (steps
    (expect-expanded (tree-view "Branches") "10" true)
    (click (button "Change one"))
    (click (button "Change all"))
    (click (button "Toggle"))
    (expect-expanded (tree-view "Branches") "10" false)
    (click (button "Reorder"))
    (click (button "Filter"))
    (expect-expanded (tree-view "Branches") "0" false)))
