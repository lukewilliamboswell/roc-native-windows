; Stop ends the job, and with it the tool: no more of its lines arrive.
(test "stop the bundled tool part way"
  (setup
    (process-fixture (asset "progress") "tests/fixtures/progress.run"))
  (expect-jobs :cancelled 1)
  (steps
    (click (button "Run tool"))
    (await-work)
    (expect-visible (text "Step 1 of 6: Reading the catalog"))
    (click (button "Stop"))
    (await-work)
    (expect-visible (text "Stopped after 1 line. Ending the job ended the tool."))
    (expect-disabled (button "Stop") true)
    (advance-time 2000)
    (await-work)
    (expect-absent (text "Step 2 of 6: Checking signatures"))
    (expect-absent (text "Finished with exit code 0."))))
