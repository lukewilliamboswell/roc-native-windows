; A counter outside Tea.lazy increments in constant work across all metrics
; because the memoized thunk is skipped. Changing the lazy key rebuilds the
; subtree linearly.
(test "lazy"
  (setup
    (window-size 900 500)
    (local-storage "tea-bench-scenario" "lazy")
    (sizes "tea-bench-size" 48 192 640))
  (steps
    (expect-growth linear)
    (expect-visible (text "Counter: 0"))
    (expect-visible (text "Heavy 0 v0"))
    (click (button "Increment"))
    (expect-growth constant)
    (expect-work (view-create = 0) (view-remove = 0))
    (expect-visible (text "Counter: 1"))
    (expect-visible (text "Heavy 0 v0"))
    (click (button "Change heavy"))
    (expect-growth linear)
    (expect-work (view-create = 0) (view-remove = 0))
    (expect-visible (text "Heavy version: 1"))
    (expect-visible (text "Heavy 0 v1"))))
