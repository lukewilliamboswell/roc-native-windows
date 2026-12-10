(test "map-200-flow-lines"
  (setup (local-storage "bench-scenario" "map-200-flow-lines") (local-storage "bench-size" "200"))
  (steps
    (await-work)
    (pinch (test-id "bench-canvas") 500 500 2.0)
    (expect-work (geometry-prepare = 0) (buffer-prepare = 0))
    (drag (test-id "bench-canvas") 300 500 700 500 20)
    (expect-work (geometry-prepare = 0) (buffer-prepare = 0))
    (pinch (test-id "bench-canvas") 500 500 0.5)
    (await-work)))
