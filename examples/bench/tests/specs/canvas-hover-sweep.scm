(test "canvas-hover-sweep"
  (setup (local-storage "bench-scenario" "canvas-hover-sweep") (local-storage "bench-size" "500"))
  (steps
    (await-work)
    (drag (test-id "bench-canvas") 20 20 980 980 50)
    (expect-work (layer-cache-miss = 0) (geometry-prepare = 0) (buffer-prepare = 0) (a11y-virtual-nodes <= 500) (pick >= 1) (pick <= 6250))
    (drag (test-id "bench-canvas") 980 20 20 980 50)
    (expect-work (layer-cache-miss = 0) (geometry-prepare = 0) (buffer-prepare = 0) (a11y-virtual-nodes <= 500) (pick >= 1) (pick <= 6250))))
