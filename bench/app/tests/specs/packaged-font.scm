(test "packaged-font"
  (setup (local-storage "bench-scenario" "packaged-font") (local-storage "bench-size" "6"))
  (steps
    (click (button "Change one"))
    (expect-visible (text "Item 0: 1"))
    (click (button "Change all"))
    (expect-visible (text "Item 5: 1"))))
