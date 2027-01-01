; A virtualized Signals ordered-list island embedded in TEA with Tea.lazy
; and an O(changed) delta protocol. Toggling, moving, and emitting selection
; events back to TEA must stay constant as the island list grows.
(test "island"
  (setup
    (window-size 900 500)
    (local-storage "tea-bench-scenario" "island")
    (sizes "tea-bench-size" 100 400 1600))
  (limits
    ; TODO(generic-record-write)
    (growth 2 :allocated-bytes 1.1 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record")
    (growth 3 :allocated-bytes 0.6 :fix "UPSTREAM_COMPILER_BUGS.md#an-unspecialized-build-copies-a-list-written-through-a-generic-record"))
  (steps
    (expect-growth linear)
    (expect-visible (text "Item 0"))
    (expect-visible (text "Selected: none"))
    (click (button "Toggle first"))
    (expect-growth constant)
    (expect-visible (text "Item 0 (done)"))
    (click (button "Move in sight"))
    (expect-growth constant)
    (expect-visible (within (test-id "island-row-5") (text "Item 5")))
    (click (test-id "island-row-5"))
    (expect-growth constant)
    (expect-visible (text "Selected: Item 5"))))
