(test "the app exits while a job runs and another waits"
  (setup
    (worker-pool 1))
  (steps
    (click (button "Nap"))
    (click (button "Count"))
    (wait 200)
    (expect-visible (text "Not slept"))))
