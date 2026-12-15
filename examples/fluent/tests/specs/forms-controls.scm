(test "Forms suite: NumberBox, paired RangeSlider, 3-step Wizard with UndoStack, Forms.field, masks, and pickers"
  (setup (window-size 1120 740))
  (steps
    ; Basic Input: NumberBox, Precision Range, and 3-step Forms.wizard + UndoStack
    (select (list-box "Categories") "basic-input")
    (expect-visible (text "Forms NumberBox & Precision Range"))
    (expect-visible (text "NumberBox: 24 seats · $149.50"))
    (expect-visible (text "Forms 3-Step Wizard & UndoStack"))

    ; Edit wizard project name and verify Undo / Redo history
    (fill (text-field "Wizard project name") "Fluent 0.4")
    (expect-text (text-field "Wizard project name") "Fluent 0.4")
    (click (button "Undo name"))
    (expect-text (text-field "Wizard project name") "Fluent Studio")
    (click (button "Redo name"))
    (expect-text (text-field "Wizard project name") "Fluent 0.4")

    ; Step through all 3 steps of Forms.wizard to completion
    (click (button "Next"))
    (click (button "Next"))
    (expect-visible (text "Workspace: Fluent 0.4"))
    (click (button "Finish"))
    (expect-visible (text "Provisioned workspace: Fluent 0.4."))

    ; Text & Pickers: Forms.field, Check validation, masked inputs, choice controls, and DateRangePicker
    (select (list-box "Categories") "text-pickers")
    (fill (search-box "Quick command") "find")
    (press-escape (search-box "Quick command"))
    (expect-text (search-box "Quick command") "")
    (expect-visible (text "Press Enter to run a command."))
    (fill (search-box "Quick command") "open")
    (press-enter (search-box "Quick command"))
    (expect-visible (text "Submitted command: open"))
    (expect-visible (text "Forms Field & Masked Input"))
    (expect-visible (text "Searchable Choice, Tags & Date Range"))
    (expect-visible (text "Masked raw: phone=5552345678 · sku=FL2040"))
    (expect-visible (text "Selected window: 2026-12-01 to 2026-12-15 (15 days)"))
    (fill (text-field "Owner email") "invalid-email")
    (expect-text (text-field "Owner email") "invalid-email")
    (fill (text-field "Owner email") "release@fluent.example")
    (expect-text (text-field "Owner email") "release@fluent.example")))
