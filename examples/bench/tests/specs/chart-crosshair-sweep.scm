(test "chart-crosshair-sweep"
  (setup (local-storage "bench-scenario" "chart-crosshair-sweep") (local-storage "bench-size" "60"))
  (steps
    (await-work)
    (drag (test-id "bench-canvas") 100 500 900 500 30)
    (expect-work (layer-cache-miss = 0) (geometry-prepare = 0))
    (drag (test-id "bench-canvas") 900 500 100 500 30)
    (expect-work (layer-cache-miss = 0) (geometry-prepare = 0))))
