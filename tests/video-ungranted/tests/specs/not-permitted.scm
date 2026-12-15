(test "The grant check precedes source access"
  (steps
    (await-work)
    (expect-visible (text "Failed(NotGranted)"))))
