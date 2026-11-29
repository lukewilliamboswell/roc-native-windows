(test "shader"
  (setup (local-storage "bench-scenario" "shader") (local-storage "bench-size" "6"))
  (steps
    (await-work)
    (click (button "Advance shader"))
    (await-work)
    (expect-shader (shader-view "Bench shader") "rendered")
    (click (button "Change one"))))
