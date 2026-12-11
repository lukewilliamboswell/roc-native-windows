(test "sticky-grid-scroll"
  (setup (window-size 720 520) (local-storage "bench-scenario" "sticky-grid-scroll") (local-storage "bench-size" "1000"))
  (steps
    (await-work)
    (wheel (test-id "bench-virtual-grid") 500 500 40 0)
    (expect-work (roc-turn = 0) (sticky-resolve >= 1))
    (wheel (test-id "bench-virtual-grid") 500 500 0 12)
    (expect-work (roc-turn = 0))
    (scroll-to-index (test-id "bench-virtual-grid") 12)
    (await-work)
    (wheel (test-id "bench-virtual-grid") 500 500 -40 0)
    (await-work)))
