(test "an info bar is found by its text"
  (setup (window-size 1040 780))
  (steps
    (select (tabs "Sample pages") "components")
    (expect-visible (text "Fluent 2 components"))
    (expect-visible (text "Badges, banners, links, expanders, menus and vector glyphs adapt automatically to Light, Dark and High Contrast."))
    (expect-text (text "Fluent 2 components") "Fluent 2 components: Badges, banners, links, expanders, menus and vector glyphs adapt automatically to Light, Dark and High Contrast.")))
