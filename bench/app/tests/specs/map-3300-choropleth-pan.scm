(test "map-3300-choropleth-pan"
  (setup (local-storage "bench-scenario" "map-3300-choropleth-pan") (local-storage "bench-size" "400"))
  (steps
    (await-work)
    (pinch (test-id "bench-canvas") 500 500 2.0)
    (await-work)
    (drag (test-id "bench-canvas") 250 500 750 500 30)
    (drag (test-id "bench-canvas") 750 500 250 500 30)
    (expect-work (layer-cache-hit >= 30) (geometry-prepare = 0) (buffer-prepare = 0) (roc-turn <= 10))
    (drag (test-id "bench-canvas") 500 250 500 750 30)
    (expect-work (layer-cache-hit >= 25) (geometry-prepare = 0) (buffer-prepare = 0) (roc-turn <= 10))))
