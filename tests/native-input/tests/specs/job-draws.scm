(test "a job draws its own random stream and reads virtual time"
  (setup
    (initial-time 1700000000000))
  (steps
    (advance-time 250)
    (click (button "Draw"))
    (await-work)
    (expect-visible (text "Drew dd2fd5cdd9487611 at 1700000000250, Ok(0)"))))
