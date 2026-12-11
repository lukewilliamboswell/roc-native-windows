(test "windows"
  (setup (local-storage "bench-scenario" "windows") (local-storage "bench-size" "4"))
  (steps
    (expect-visible (window "Window 3"))
    (click (button "Change one"))
    (click (button "Change all"))
    (expect-visible (within (window "Window 3") (text "Item 3: 1")))))
