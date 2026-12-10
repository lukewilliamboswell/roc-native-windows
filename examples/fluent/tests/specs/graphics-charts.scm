(test "Graphics & Surfaces: @viz.* canvas, Format locale switching, micro-charts, and core analytical Charts"
  (setup (window-size 1120 740))
  (steps
    (select (combo-box "Mode") "light")
    (select (combo-box "Theme") "iris")
    (select (list-box "Categories") "graphics")

    ; Retained Vector Canvas with @viz.* host tokens and interactive mark picking
    (expect-visible (text "Retained Vector Canvas"))
    (expect-visible (text "Selected: Tokens — Palette & Type (42 tokens)"))
    (click-mark (test-id "fluent-canvas") "nodes" 2)
    (expect-visible (text "Selected: Controls — Fluent 2 UI (36 widgets)"))

    ; Micro-charts and live Format locale readouts
    (expect-visible (text "Micro-Charts & Format Readouts"))
    (expect-visible (text "Compact: 1.5M · Currency: $84,250.75"))
    (select (combo-box "Format locale") "de-DE")
    (expect-visible (text "Compact: 1,5M · Currency: 84.250,75 €"))

    ; Core analytical Charts adapt cleanly across Light & Dark mode
    (expect-visible (text "Core Analytical Charts"))
    (expect-visible (text "Render Throughput (LineChart)"))
    (expect-visible (text "Controls vs Specs (BarChart)"))
    (expect-visible (text "Platform Mix (DonutChart)"))
    (screenshot "graphics-charts-iris-light")

    (select (combo-box "Mode") "dark")
    (expect-status "Category: Graphics & Surfaces" "Theme: Iris" "Mode: Dark" "Backdrop: Mica")
    (screenshot "graphics-charts-iris-dark")))
