(test "mixed-script"
  (setup (local-storage "bench-scenario" "mixed-script") (local-storage "bench-size" "6"))
  (steps
    (click (button "Change one"))
    (click (button "Change all"))))
