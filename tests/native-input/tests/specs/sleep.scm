(test "a sleeping job leaves its only worker thread to another job"
  (setup
    (worker-pool 1))
  (steps
    (click (button "Nap"))
    (click (button "Count"))
    (wait 1000)
    (expect-visible (text "Counted"))
    (expect-visible (text "Not slept"))
    (await-work)
    (expect-visible (text "Slept"))))
