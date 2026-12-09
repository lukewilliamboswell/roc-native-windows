(test "canvas-first-frame"
  (setup (local-storage "bench-scenario" "canvas-first-frame") (local-storage "bench-size" "2500"))
  (steps
    (await-work)
    (expect-visible (text "canvas-first-frame: 2500"))
    (click (button "Toggle"))
    (expect-visible (text "Canvas hidden"))
    (click (button "Toggle"))
    (await-work)
    (expect-absent (text "Canvas hidden"))))
