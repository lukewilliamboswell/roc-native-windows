(test "a simulated program that fails to start is not found"
  (setup
    (process-fixture "missing-tool" "tests/fixtures/missing.run"))
  (steps
    (click (button "Missing"))
    (await-work)
    (expect-visible (text "NotFound"))))
