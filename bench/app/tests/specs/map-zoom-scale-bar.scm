(test "map-zoom-scale-bar"
  (setup (local-storage "bench-scenario" "map-zoom-scale-bar") (local-storage "bench-size" "200"))
  (steps
    (await-work)
    (pinch (test-id "bench-canvas") 500 500 2.0)
    (await-work)
    (pinch (test-id "bench-canvas") 500 500 2.0)
    (await-work)
    (pinch (test-id "bench-canvas") 500 500 0.5)
    (await-work)
    (ctrl-wheel (test-id "bench-canvas") 500 500 -4)
    (await-work)))
