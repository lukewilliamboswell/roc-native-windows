(test "handle roc-todos deep links on cold launch and warm single-instance activation"
  (setup
    (launch-url "roc-todos://filter?q=agenda"))
  (steps
    (expect-text (test-id "active-deep-link") "roc-todos://filter?q=agenda")
    (fill (text-field "New to-do") "Send the agenda")
    (click (button "Add"))
    (fill (text-field "New to-do") "Review the budget")
    (click (button "Add"))
    (expect-visible (checkbox "Send the agenda"))
    (expect-absent (checkbox "Review the budget"))
    (second-instance "roc-todos://filter?q=budget")
    (expect-text (test-id "active-deep-link") "roc-todos://filter?q=budget")
    (expect-visible (checkbox "Review the budget"))
    (expect-absent (checkbox "Send the agenda"))))
