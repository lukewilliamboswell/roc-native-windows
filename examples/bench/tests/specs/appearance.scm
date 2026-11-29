(test "appearance"
  (setup (local-storage "bench-scenario" "appearance") (local-storage "bench-size" "6"))
  (steps
    (click (button "Switch appearance"))
    (click (button "Switch appearance"))
    (click (button "Change one"))
    (expect-checked (checkbox "Pick 0") true)))
