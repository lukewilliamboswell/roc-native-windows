(test "capture all Fluent 2 Gallery pages in Light mode (Windows 11 Default)"
  (setup (window-size 1120 740))
  (steps
    (select (combo-box "Mode") "light")
    (select (combo-box "Theme") "default")
    (select (combo-box "Backdrop") "mica")
    (expect-status "Category: Tokens & Themes" "Theme: Windows 11 Default" "Mode: Light" "Backdrop: Mica")
    (screenshot "01-tokens-light")

    (select (list-box "Categories") "basic-input")
    (expect-visible (text "Buttons & Hyperlinks"))
    (screenshot "02-basic-input-light")

    (select (list-box "Categories") "text-pickers")
    (expect-visible (text "Text Fields & Validation"))
    (screenshot "03-text-pickers-light")

    (select (list-box "Categories") "collections")
    (expect-visible (text "Editable DataGrid"))
    (screenshot "04-collections-light")

    (select (list-box "Categories") "layout")
    (expect-visible (text "Tabs — Underline & Segmented"))
    (screenshot "05-layout-light")

    (select (list-box "Categories") "status-overlays")
    (expect-visible (text "InfoBar Severities"))
    (screenshot "06-status-overlays-light")

    (select (list-box "Categories") "graphics")
    (expect-visible (text "Retained Vector Canvas"))
    (screenshot "07-graphics-light")

    (select (list-box "Categories") "status-overlays")
    (click (button "Open ContentDialog"))
    (expect-visible (dialog "Apply Fluent 2 preset"))
    (screenshot (dialog "Apply Fluent 2 preset") "08-dialog-light")
    (dismiss (dialog "Apply Fluent 2 preset"))
    (expect-absent (dialog "Apply Fluent 2 preset"))))
