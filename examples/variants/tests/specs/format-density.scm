(test "pure-Roc Format locale presets, density switcher, and responsive breakpoints work with Grants.none"
  (setup (window-size 1040 620))
  (steps
    (expect-visible (text "Release build"))
    (expect-visible (text "Formatted: 128,450.75 · $48,920.50 · 3.3 MiB · 2026-12-09"))
    (expect-visible (text "Breakpoint: Expanded (1008-1439 DIP) · Density: Standard"))

    (select (combo-box "Locale preset") "de-DE")
    (expect-visible (text "Formatted: 128.450,75 · 48.920,50 € · 3,3 MiB · 2026-12-09"))

    (select (radio-group "Density") "compact")
    (expect-selection (radio-group "Density") "compact")
    (expect-visible (text "Breakpoint: Expanded (1008-1439 DIP) · Density: Compact"))

    (resize-window 800 620)
    (expect-visible (text "Breakpoint: Medium (640-1007 DIP) · Density: Compact"))

    (resize-window 520 620)
    (expect-visible (text "Breakpoint: Compact (< 640 DIP) · Density: Compact"))))
