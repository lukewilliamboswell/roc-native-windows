(test "Inspect and trace hand-offs from the keyboard"
  (setup (window-size 1160 876))
  (steps
    (await-work)
    (key-press (test-id "workflow") "ArrowRight")
    (key-press (test-id "workflow") "Enter")
    (expect-visible (text "Order intake → Stock check · Flow"))
    (screenshot "keyboard")
    (key-press (test-id "workflow") "ArrowRight")
    (key-press (test-id "workflow") "Space")
    (expect-visible (text "Stock check → Picking · Flow"))
    (screenshot "next-step")))
