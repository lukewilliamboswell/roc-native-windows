; Each use runs its program to the end. The assertions hold for the
; fixtures and for the real programs, so `record-fixtures` on this spec
; writes all three fixtures (see README.md).
(test "each use runs its program to the end"
  (setup
    (process-fixture (asset "progress") "tests/fixtures/progress.run")
    (process-fixture "powershell.exe" "tests/fixtures/report.run")
    (process-fixture "certutil.exe" "tests/fixtures/certutil.run"))
  (steps
    (click (button "Run tool"))
    (await-work)
    (advance-time 2000)
    (await-work)
    (expect-visible (text "Finished 6 steps"))
    (expect-visible (text "Finished with exit code 0."))
    (click (button "Run script"))
    (await-work)
    (expect-visible (text "The script printed 6 lines."))
    (files "tests/fixtures/notes.txt")
    (await-work)
    (expect-visible (text "SHA-256 of notes.txt"))))
