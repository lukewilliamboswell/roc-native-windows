(test "clicking a region selects it on the map and in the table"
  (setup (window-size 1000 760))
  (steps
    (select (tabs "Views") "regions")
    (expect-visible (text "Selected region: none"))
    (await-work)
    (expect-mark-count (test-id "map") "regions" 12)
    (expect-a11y-label (test-id "map") "regions" 107 "Glenrock, 830 mm")
    (drag (test-id "map") 577 475 577 475 1)
    (expect-visible (text "Selected region: Glenrock, 830 mm"))
    (expect-row-selected (list-view "Regions") "107")
    (select-row (list-view "Regions") "111")
    (expect-visible (text "Selected region: Kestrel Bay, 1240 mm"))))
