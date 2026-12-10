(test "ctrl-wheel zooms the time series about the pointer with Y locked"
  (setup (window-size 1000 760))
  (steps
    (expect-visible (text "Chart: Zoom 1.00x, pan 0, 0"))
    (expect-visible (text "Samples 0 to 11999"))
    (await-work)
    (ctrl-wheel (test-id "series-chart") 500 500 2)
    (expect-visible (text "Chart: Zoom 1.49x, pan -177, 0"))
    (expect-visible (text "Samples 1978 to 10022"))
    (await-work)
    (ctrl-wheel (test-id "series-chart") 500 500 -2)
    (expect-visible (text "Chart: Zoom 1.00x, pan 0, 0"))
    (expect-visible (text "Samples 0 to 11999"))))
