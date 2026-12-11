(test "chart-100k-line-zoom-x"
  (setup (local-storage "bench-scenario" "chart-100k-line-zoom-x") (local-storage "bench-size" "5000"))
  (steps
    (await-work)
    (ctrl-wheel (test-id "bench-canvas") 500 500 4)
    (await-work)
    (drag (test-id "bench-canvas") 700 500 300 500 20)
    (await-work)
    (ctrl-wheel (test-id "bench-canvas") 500 500 -4)
    (await-work)))
