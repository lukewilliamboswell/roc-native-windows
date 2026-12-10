(test "virtual-grid-100k"
  (setup (local-storage "bench-scenario" "virtual-grid-100k") (local-storage "bench-size" "100000"))
  (steps
    (await-work)
    (wheel (test-id "bench-virtual-grid") 500 500 0 8)
    (expect-work (roc-turn = 0) (virtual-window-shift = 0))
    (scroll-to-index (test-id "bench-virtual-grid") 10)
    (await-work)
    (scroll-to-index (test-id "bench-virtual-grid") 0)
    (await-work)
    (click (button "Change one"))
    (await-work)))
