(test "map-50k-symbols-atlas"
  (setup (local-storage "bench-scenario" "map-50k-symbols-atlas") (local-storage "bench-size" "2000"))
  (steps
    (await-work)
    (pinch (test-id "bench-canvas") 500 500 2.0)
    (await-work)
    (drag (test-id "bench-canvas") 200 500 800 500 30)
    (expect-work (layer-cache-hit >= 20) (geometry-prepare = 0) (buffer-prepare = 0) (roc-turn <= 10))
    (drag (test-id "bench-canvas") 800 500 200 500 30)
    (expect-work (layer-cache-hit >= 20) (geometry-prepare = 0) (buffer-prepare = 0) (roc-turn <= 10))))
