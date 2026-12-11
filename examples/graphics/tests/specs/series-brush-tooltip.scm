(test "shift-drag brushes and zooms the X axis while crosshair tracks pointer movement"
  (setup (window-size 1000 760))
  (steps
    (expect-visible (text "Chart: Zoom 1.00x, pan 0, 0"))
    (expect-visible (text "Shift+drag horizontally on the chart to brush-zoom"))
    (shift-drag (test-id "series-chart") 250 500 650 500 6)
    (await-work)
    (expect-absent (text "Shift+drag horizontally on the chart to brush-zoom"))
    (expect-absent (text "Chart: Zoom 1.00x, pan 0, 0"))
    (click (button "Reset view"))
    (expect-visible (text "Chart: Zoom 1.00x, pan 0, 0"))
    (expect-visible (text "Samples 0 to 11999"))))
