(test "clicking a stage selects it and rings it"
  (setup (window-size 1000 760))
  (steps
    (select (tabs "Views") "graph")
    (expect-visible (text "Selected stage: none"))
    (await-work)
    (expect-canvas-pixel (test-id "graph") 260 90 "#438EB8" 2)
    (expect-canvas-pixel (test-id "graph") 280 90 "#FCFCFD" 2)
    (drag (test-id "graph") 361 300 361 300 1)
    (expect-visible (text "Selected stage: Parser"))
    (await-work)
    (expect-canvas-pixel (test-id "graph") 280 90 "#1F5FD6" 24)
    (drag (test-id "graph") 639 767 639 767 1)
    (expect-visible (text "Selected stage: Warnings"))))
