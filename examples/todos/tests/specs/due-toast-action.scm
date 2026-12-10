(test "send due-task notification and mark task done from toast action button"
  (setup
    (initial-time 1805000399999)
    (regional-fixture "tests/fixtures/eastern-spring.txt"))
  (steps
    (fill (text-field "New to-do") "March review")
    (set-date (date-picker "New due date") (date 2027 3 14))
    (click (button "Add"))
    (advance-time 1)
    (tick-interval 60000)
    (expect-toast "due-1" "Task Due")
    (activate-toast "due-1" "done")
    (expect-checked (checkbox "March review") true)
    (expect-visible (text "0 remaining"))))
