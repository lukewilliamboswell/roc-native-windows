(test "a simulated program that runs until killed ends with exit code 1"
  (setup
    (process-fixture "looper" "tests/fixtures/looper.run"))
  (steps
    (click (button "Kill"))
    (await-work)
    (expect-visible (text "Killed after tick, exit 1"))))
