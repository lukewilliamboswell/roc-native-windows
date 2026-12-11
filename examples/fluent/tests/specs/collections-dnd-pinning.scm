(test "Collections & Data: virtualized DataGrid pinning & CustomCell, TreeGrid, in-scene drag-reorder, and anchored flyout"
  (setup (window-size 1120 740))
  (steps
    (select (list-box "Categories") "collections")
    (expect-visible (text "Editable DataGrid"))
    (expect-visible (text "Multi-Column TreeGrid"))
    (expect-visible (text "In-Scene Drag-Reorder & Anchored Flyout"))

    ; Virtualized ListView sorting
    (press-column (list-view "Control catalog") "name")
    (expect-sort (list-view "Control catalog") "name" ascending)

    ; Virtualized DataGrid with PinLeft + CustomCell + inline editing
    (begin-cell (data-grid "Component quality metrics") 2 "score")
    (fill-cell (data-grid "Component quality metrics") "95")
    (commit-cell (data-grid "Component quality metrics"))
    (expect-cell-text (data-grid "Component quality metrics") 2 "score" "95")

    ; Export DataGrid rows as CSV via Files.save_file
    (save-file-at "component-metrics.csv")
    (click (button "Export CSV..."))
    (await-work)
    (expect-text (test-id "csv-export-status") "Saved component-metrics.csv (241 B)")
    (cancel-save-file)
    (click (button "Export CSV..."))
    (await-work)
    (expect-text (test-id "csv-export-status") "Export cancelled")

    ; Scroll down so the drag-reorder card is inside the viewport, then test in-scene drag-and-drop
    (wheel (test-id "gallery-content") 10 50 0 600)
    (expect-visible (text "Queue order: default > iris > forest > amber"))
    (drag-drop (test-id "queue-src-amber") (test-id "queue-dst-default") before)
    (expect-visible (text "Queue order: amber > default > iris > forest"))
    (expect-visible (text "Moved amber before default."))

    ; Coordinate-anchored Fluent flyout toggle
    (expect-visible (text "Flyout: Closed"))
    (click (button "Open anchored flyout"))
    (expect-visible (text "Flyout: Open"))))
