(test "a drag pans a zoomed time series along X and stops at its last sample"
  (setup (window-size 1000 760))
  (steps
    (ctrl-wheel (test-id "series-chart") 500 500 2)
    (await-work)
    (expect-visible (text "Chart: Zoom 1.49x, pan -177, 0"))
    (drag (test-id "series-chart") 600 500 400 500 10)
    (expect-visible (text "Chart: Zoom 1.49x, pan -321, 0"))
    (expect-visible (text "Samples 3587 to 11631"))
    (drag (test-id "series-chart") 900 500 100 500 10)
    (expect-visible (text "Chart: Zoom 1.49x, pan -354, 0"))
    (expect-visible (text "Samples 3956 to 11999"))
    (await-work)))
