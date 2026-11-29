(test "effects"
  (setup (local-storage "bench-scenario" "effects") (local-storage "bench-size" "6"))
  (steps
    (expect-interval 1000 6)
    (tick-interval 1000)
    (expect-visible (text "Item 5: 1"))
    (click (button "Change one"))
    (expect-visible (text "Item 0: 2"))
    ; Six completions queued before one pump tick are six turns and one
    ; native sync, as in a running app (effects-3).
    (tick-interval 1000 coalesced)
    (expect-work (roc-turn = 6) (surface-sync = 1) (arrange <= 1))
    (expect-visible (text "Item 0: 3"))
    (expect-visible (text "Item 5: 2"))))
