; The bundled tool's lines reach the page as it prints them: the fixture
; pauses 400 ms between steps, on the spec's virtual clock.
(test "show the bundled tool's output as it arrives"
  (setup
    (process-fixture (asset "progress") "tests/fixtures/progress.run"))
  (steps
    (click (button "Run tool"))
    (await-work)
    (expect-visible (text "Running…"))
    (expect-visible (text "Step 1 of 6: Reading the catalog"))
    (expect-absent (text "Step 2 of 6: Checking signatures"))
    (expect-disabled (button "Run tool") true)
    (advance-time 400)
    (await-work)
    (expect-visible (text "Step 2 of 6: Checking signatures"))
    (expect-absent (text "Step 3 of 6: Indexing records"))
    (advance-time 1600)
    (await-work)
    (expect-visible (text "Step 6 of 6: Writing the summary"))
    (expect-visible (text "Finished 6 steps"))
    (expect-visible (text "Finished with exit code 0."))
    (expect-disabled (button "Stop") true)))
