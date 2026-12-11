(test "images"
  (setup (local-storage "bench-scenario" "images") (local-storage "bench-size" "6"))
  (steps
    (await-work)
    (expect-visible (image "Swatch 5"))
    (click (button "Change one"))
    (await-work)
    (click (button "Change all"))
    (await-work)
    (expect-visible (image "Swatch 0"))))
