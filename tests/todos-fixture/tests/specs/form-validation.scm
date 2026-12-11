(test "validate new task form with Forms.Check and recover on valid submit"
  (steps
    (fill (text-field "New to-do") "x")
    (click (button "Add"))
    (expect-visible (text "Use at least 2 characters"))
    (expect-visible (text "0 remaining"))
    (fill (text-field "New to-do") "Write release notes")
    (click (button "Add"))
    (expect-visible (checkbox "Write release notes"))
    (expect-visible (text "1 remaining"))))
