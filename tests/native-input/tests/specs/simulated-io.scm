(test "carry simulated connection, process and job-input fixtures"
  (setup
    (tcp-fixture "echo.test" 7 "tests/fixtures/echo.tcp")
    (process-fixture (asset "tool") "tests/fixtures/tool.run")
    (job-inputs "tests/fixtures/job.inputs"))
  (steps
    (expect-slider (slider "Divider") 35)
    (click (button "Draw"))
    (await-work)
    (expect-visible (text "Drew 0011223344556677 at 1733650000000, Ok(0)"))))
