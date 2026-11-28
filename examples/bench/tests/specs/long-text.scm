(test "long-text"
  (setup (local-storage "bench-scenario" "long-text") (local-storage "bench-size" "40"))
  (steps
    (click (button "Change one"))
    (click (button "Switch appearance"))))
