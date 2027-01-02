; Stacks nested to a depth. Changing the innermost leaf creates no views and
; emits constant command bytes while diffing walks the depth linearly.
(test "depth"
  (setup
    (local-storage "tea-bench-scenario" "depth")
    (sizes "tea-bench-size" 8 32 128))
  (steps
    (expect-growth linear)
    (expect-visible (text "Leaf 0"))
    (click (button "Change leaf"))
    (expect-growth linear)
    (expect-work (view-create = 0) (view-remove = 0))
    (expect-visible (text "Leaf 1"))
    (click (button "Change all"))
    (expect-growth linear)
    (expect-visible (text "Leaf 2"))
    (expect-visible (text "0.1"))
    (expect-visible (text "7.1"))))
