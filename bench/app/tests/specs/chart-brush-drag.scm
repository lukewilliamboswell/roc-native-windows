(test "chart-brush-drag"
  (setup (local-storage "bench-scenario" "chart-brush-drag") (local-storage "bench-size" "5000"))
  (steps
    (await-work)
    (shift-drag (test-id "bench-canvas") 200 500 750 500 30)
    (expect-work (layer-cache-miss = 0) (geometry-prepare = 0) (buffer-prepare = 0))
    (expect-text (test-id "bench-brush-state") "brushed")))
