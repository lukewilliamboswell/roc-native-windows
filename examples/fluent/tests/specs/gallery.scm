(test "navigate all seven Fluent 2 Gallery categories and exercise interactive controls"
  (setup (window-size 1120 740))
  (steps
    ; Initial status bar and Tokens & Themes page
    (expect-status "Category: Tokens & Themes" "Theme: Windows 11 Default" "Mode: System" "Backdrop: Mica")
    (expect-visible (text "Typography Ramp"))
    (expect-visible (text "Surface & Elevation Swatches"))

    ; Switch Mode, Theme, and Backdrop live
    (select (combo-box "Mode") "dark")
    (select (combo-box "Theme") "iris")
    (select (combo-box "Backdrop") "acrylic")
    (expect-status "Category: Tokens & Themes" "Theme: Iris" "Mode: Dark" "Backdrop: Acrylic")
    (expect-visible (text "Accent #635BFF — Electric indigo accent paired with cool lavender-tinted Fluent surfaces."))

    ; Return to Light + Windows 11 Default + Mica
    (select (combo-box "Mode") "light")
    (select (combo-box "Theme") "default")
    (select (combo-box "Backdrop") "mica")
    (expect-status "Category: Tokens & Themes" "Theme: Windows 11 Default" "Mode: Light" "Backdrop: Mica")

    ; Navigate to Basic Input category
    (select (list-box "Categories") "basic-input")
    (expect-status "Category: Basic Input" "Theme: Windows 11 Default" "Mode: Light" "Backdrop: Mica")

    ; Basic Input controls
    (click (button "Accent"))
    (expect-visible (text "Pressed Accent button. (1 clicks)"))
    (expect-checked (checkbox "Enable all Fluent effects") mixed)
    (toggle (checkbox "Enable all Fluent effects"))
    (expect-checked (checkbox "Enable all Fluent effects") true)
    (expect-checked (checkbox "High-visibility focus ring") true)
    (toggle (toggle-switch "Compact rows"))
    (expect-checked (toggle-switch "Compact rows") true)
    (select (radio-group "Control density") "compact")
    (expect-selection (radio-group "Control density") "compact")
    (set-slider (slider "Corner radius (DIP)") 12)
    (expect-slider (slider "Corner radius (DIP)") 12)
    (expect-visible (text "Radius: 12 DIP"))
    (set-range (range-slider "Luminance window") 15 85)
    (expect-range (range-slider "Luminance window") 15 85)
    (expect-visible (text "Range: 15% to 85%"))

    ; Text & Pickers
    (select (list-box "Categories") "text-pickers")
    (expect-status "Category: Text & Pickers" "Theme: Windows 11 Default" "Mode: Light" "Backdrop: Mica")
    (fill (text-field "Display name") "WinUI 3 Reference")
    (expect-text (text-field "Display name") "WinUI 3 Reference")
    (fill (text-field "Passphrase") "fluent-2-valid")
    (set-date (date-field "Release date") (date 2027 3 15))
    (set-time (time-field "Deploy window") (time 9 45))
    (expect-date (date-field "Release date") (date 2027 3 15))
    (expect-time (time-field "Deploy window") (time 9 45))
    (expect-visible (text "Scheduled: 2027-03-15 at 09:45"))

    ; Collections & Data
    (select (list-box "Categories") "collections")
    (expect-status "Category: Collections & Data" "Theme: Windows 11 Default" "Mode: Light" "Backdrop: Mica")
    (select (list-box "Pinned palettes") "forest")
    (expect-selection (list-box "Pinned palettes") "forest")
    (collapse (tree-view "Project explorer") "dir-tokens")
    (expect-expanded (tree-view "Project explorer") "dir-tokens" false)
    (expand (tree-view "Project explorer") "dir-tokens")
    (expect-expanded (tree-view "Project explorer") "dir-tokens" true)
    (press-column (list-view "Control catalog") "name")
    (expect-sort (list-view "Control catalog") "name" ascending)
    (press-column (list-view "Control catalog") "name")
    (expect-sort (list-view "Control catalog") "name" descending)
    (begin-cell (data-grid "Component quality metrics") 1 "score")
    (fill-cell (data-grid "Component quality metrics") "99")
    (commit-cell (data-grid "Component quality metrics"))
    (expect-cell-text (data-grid "Component quality metrics") 1 "score" "99")

    ; Layout & Navigation
    (select (list-box "Categories") "layout")
    (expect-status "Category: Layout & Navigation" "Theme: Windows 11 Default" "Mode: Light" "Backdrop: Mica")
    (select (tabs "Underline navigation") "specs")
    (expect-visible (text "Underline tabs highlight the active section with a 3 DIP accent pill."))
    (select (tabs "Segmented view switcher") "compact")
    (expect-visible (text "Compact layout tightens stack gaps to 4/8 DIP."))
    (click (toolbar-button "Save"))
    (expect-visible (text "Toolbar: Saved layout changes."))
    (wheel (test-id "gallery-content") 10 50 0 600)
    (drop-files (file-drop-target "Drop design assets") "tests/fixtures/sample.txt")
    (expect-visible (text "Received 1 file(s): sample.txt"))
    (wheel (test-id "gallery-content") 10 50 0 -600)

    ; Status & Overlays + ContentDialog
    (select (list-box "Categories") "status-overlays")
    (expect-status "Category: Status & Overlays" "Theme: Windows 11 Default" "Mode: Light" "Backdrop: Mica")
    (expect-visible (text "Informational"))
    (expect-visible (text "Success"))
    (expect-visible (text "Warning"))
    (expect-visible (text "Critical"))
    (expect-progress (progress-bar "Determinate bar") (determinate 68 100))
    (click (button "Open ContentDialog"))
    (expect-visible (dialog "Apply Fluent 2 preset"))
    (click (within (dialog "Apply Fluent 2 preset") (button "Apply preset")))
    (expect-absent (dialog "Apply Fluent 2 preset"))
    (expect-visible (text "Applied Fluent 2 preset from ContentDialog."))

    ; Graphics & Surfaces
    (select (list-box "Categories") "graphics")
    (expect-status "Category: Graphics & Surfaces" "Theme: Windows 11 Default" "Mode: Light" "Backdrop: Mica")
    (expect-visible (text "Selected: Tokens — Palette & Type (42 tokens)"))
    (click (button "Zoom 1.5x"))
    (expect-visible (text "Viewport: 1.50x · Pan (-90, -36)"))
    (click (button "Reset view"))
    (expect-visible (text "Viewport: 1.00x · Pan (0, 0)"))))
