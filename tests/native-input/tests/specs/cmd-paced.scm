(test "a simulated program's lines arrive on virtual time"
  (setup
    (process-fixture "tool" "tests/fixtures/paced.run"))
  (steps
    (click (button "Lines"))
    (await-work)
    (expect-visible (text "Line one after 1 lines, open"))
    (advance-time 99)
    (await-work)
    (expect-visible (text "Line one after 1 lines, open"))
    (advance-time 1)
    (await-work)
    (expect-visible (text "Line two after 2 lines, open"))
    (advance-time 250)
    (await-work)
    (expect-visible (text "Line three after 3 lines, ended"))))
