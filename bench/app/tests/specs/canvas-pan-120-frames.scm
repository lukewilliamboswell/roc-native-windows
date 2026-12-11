(test "canvas-pan-120-frames"
  (setup (local-storage "bench-scenario" "canvas-pan-120-frames") (local-storage "bench-size" "2500"))
  (steps
    (await-work)
    (drag (test-id "bench-canvas") 200 500 800 500 30)
    (drag (test-id "bench-canvas") 800 500 200 500 30)
    (expect-work (layer-cache-hit >= 30) (layer-cache-miss = 1) (exposed-strip-px >= 1) (geometry-prepare = 0) (buffer-prepare = 0) (roc-turn <= 10))
    (drag (test-id "bench-canvas") 500 200 500 800 30)
    (expect-work (layer-cache-hit >= 30) (layer-cache-miss = 1) (exposed-strip-px >= 1) (geometry-prepare = 0) (buffer-prepare = 0) (roc-turn <= 10))
    (drag (test-id "bench-canvas") 500 800 500 200 30)
    (expect-work (layer-cache-hit >= 30) (layer-cache-miss = 1) (exposed-strip-px >= 1) (geometry-prepare = 0) (buffer-prepare = 0) (roc-turn <= 10))))
