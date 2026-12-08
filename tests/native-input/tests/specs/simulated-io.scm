(test "carry simulated connection, process and job-input fixtures"
  (setup
    (tcp-fixture "echo.test" 7 "tests/fixtures/echo.tcp")
    (process-fixture (asset "tool") "tests/fixtures/tool.run")
    (job-inputs "tests/fixtures/job.inputs"))
  (steps
    (expect-slider (slider "Divider") 35)))
