(test "map-shift-rect-and-alt-lasso"
  (setup (local-storage "bench-scenario" "map-shift-rect-and-alt-lasso") (local-storage "bench-size" "400"))
  (steps
    (await-work)
    (shift-drag (test-id "bench-canvas") 150 150 750 750 20)
    (expect-work (layer-cache-miss = 0) (geometry-prepare = 0) (buffer-prepare = 0))
    (expect-text (test-id "bench-map-gesture") "rect-end")
    (alt-lasso (test-id "bench-canvas") 150 150 750 150 750 750 150 750)
    (expect-work (layer-cache-miss = 0) (geometry-prepare = 0) (buffer-prepare = 0))
    (expect-text (test-id "bench-map-gesture") "lasso-end")))
