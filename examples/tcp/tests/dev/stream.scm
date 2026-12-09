; Run with the dev variant: see reuse.scm.
(test "a long response streams line by line on a connection of its own"
  (setup
    (window-size 900 900)
    (tcp-fixture "127.0.0.1" 47700 "tests/fixtures/long.tcp"))
  (steps
    (fill (text-field "Path") "/long")
    (click (button "Stream GET"))
    (await-work)
    (expect-visible (text "Line 1 of 40"))
    (expect-visible (text "Line 40 of 40"))
    (expect-visible (text "The server ended the response."))))
