(test "stopping a job that is running cancels it"
  (setup
    (worker-pool 1))
  (steps
    (click (button "Nap"))
    (wait 200)
    (expect-visible (text "Not slept"))
    (click (button "Wake"))
    (await-work)
    (expect-visible (text "Not slept"))
    (expect-visible (text "Pressed 2"))))
