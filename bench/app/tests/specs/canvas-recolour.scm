(test "canvas-recolour"
  (setup (local-storage "bench-scenario" "canvas-recolour") (local-storage "bench-size" "500"))
  (steps
    (await-work)
    (click (button "Recolour"))
    (await-work)
    (expect-work (geometry-prepare = 0) (buffer-prepare = 1) (layout-visit = 0))
    (click (button "Recolour"))
    (await-work)
    (expect-work (geometry-prepare = 0) (buffer-prepare = 1) (layout-visit = 0))))
