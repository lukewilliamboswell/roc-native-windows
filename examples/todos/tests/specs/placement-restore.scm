(test "persist debounced window placement changes and restore from storage"
  (setup
    (local-storage "window-placement" "100,60,640,700,normal,96"))
  (steps
    (move-window 120 80)
    (resize-window 700 680)
    (advance-time 300)
    (expect-text (test-id "window-placement") "120,80,700x680,normal")))
