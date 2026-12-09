(test "capture curated Fluent 2 themes across Light and Dark modes"
  (setup (window-size 1120 740))
  (steps
    (select (combo-box "Backdrop") "mica")

    (select (combo-box "Mode") "light")
    (select (combo-box "Theme") "iris")
    (expect-status "Category: Tokens & Themes" "Theme: Iris" "Mode: Light" "Backdrop: Mica")
    (screenshot "theme-iris-light")

    (select (combo-box "Mode") "dark")
    (expect-status "Category: Tokens & Themes" "Theme: Iris" "Mode: Dark" "Backdrop: Mica")
    (screenshot "theme-iris-dark")

    (select (combo-box "Mode") "light")
    (select (combo-box "Theme") "forest")
    (expect-status "Category: Tokens & Themes" "Theme: Forest" "Mode: Light" "Backdrop: Mica")
    (screenshot "theme-forest-light")

    (select (combo-box "Mode") "dark")
    (expect-status "Category: Tokens & Themes" "Theme: Forest" "Mode: Dark" "Backdrop: Mica")
    (screenshot "theme-forest-dark")

    (select (combo-box "Mode") "light")
    (select (combo-box "Theme") "amber")
    (select (list-box "Categories") "basic-input")
    (expect-status "Category: Basic Input" "Theme: Amber" "Mode: Light" "Backdrop: Mica")
    (screenshot "theme-amber-light")

    (select (combo-box "Mode") "dark")
    (expect-status "Category: Basic Input" "Theme: Amber" "Mode: Dark" "Backdrop: Mica")
    (screenshot "theme-amber-dark")

    (select (combo-box "Mode") "light")
    (select (combo-box "Theme") "rose")
    (select (list-box "Categories") "graphics")
    (expect-status "Category: Graphics & Surfaces" "Theme: Rose" "Mode: Light" "Backdrop: Mica")
    (screenshot "theme-rose-light")

    (select (combo-box "Mode") "dark")
    (expect-status "Category: Graphics & Surfaces" "Theme: Rose" "Mode: Dark" "Backdrop: Mica")
    (screenshot "theme-rose-dark")))
