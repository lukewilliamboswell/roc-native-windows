(test "arrow keys walk the stages, Enter picks the focused one, and keys zoom and pan"
  (setup (window-size 1000 760))
  (steps
    (select (tabs "Views") "graph")
    (expect-visible (text "Selected stage: none"))
    ; Focusing a stage with the arrow keys selects it.
    (key-press (test-id "graph") "ArrowRight")
    (expect-visible (text "Selected stage: Source"))
    (key-press (test-id "graph") "ArrowRight")
    (expect-visible (text "Selected stage: Lexer"))
    (key-press (test-id "graph") "ArrowLeft")
    (key-press (test-id "graph") "ArrowRight")
    (expect-visible (text "Selected stage: Lexer"))
    ; A click selects another stage; Enter clicks the focused one again.
    (drag (test-id "graph") 639 767 639 767 1)
    (expect-visible (text "Selected stage: Warnings"))
    (key-press (test-id "graph") "Enter")
    (expect-visible (text "Selected stage: Lexer"))
    ; + zooms about the centre, Ctrl+arrows pan and 0 resets the view.
    (key-press (test-id "graph") "+")
    (expect-visible (text "Graph: Zoom 1.25x, pan -90, -38"))
    (key-press (test-id "graph") "Ctrl+ArrowLeft")
    (expect-visible (text "Graph: Zoom 1.25x, pan -26, -38"))
    (key-press (test-id "graph") "-")
    (expect-visible (text "Graph: Zoom 1.00x, pan 51, 0"))
    (key-press (test-id "graph") "0")
    (expect-visible (text "Graph: Zoom 1.00x, pan 0, 0"))))
