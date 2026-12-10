(test "chart-100k-scatter"
  (setup (local-storage "bench-scenario" "chart-100k-scatter") (local-storage "bench-size" "5000"))
  (steps
    (await-work)
    (drag (test-id "bench-canvas") 200 500 800 500 30)
    (drag (test-id "bench-canvas") 800 500 200 500 30)
    (expect-work (layer-cache-hit >= 30) (layer-cache-miss <= 2) (geometry-prepare = 0) (buffer-prepare = 0) (roc-turn <= 10))
    (drag (test-id "bench-canvas") 500 200 500 800 30)
    (expect-work (layer-cache-hit >= 25) (geometry-prepare = 0) (buffer-prepare = 0) (roc-turn <= 10))))
