(test "a job that crashes is lost and the app carries on"
  (steps
    (click (button "Boom"))
    (await-work)
    (expect-visible (text "Not boomed"))
    (click (button "Count"))
    (await-work)
    (expect-visible (text "Counted"))))
