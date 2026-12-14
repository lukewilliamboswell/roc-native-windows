(test "adaptive NavigationView breakpoints, live density switcher, density_scope, and Advanced custom control"
  (setup (window-size 1120 740))
  (steps
    (select (combo-box "Mode") "light")
    (select (combo-box "Theme") "default")
    (select (combo-box "Backdrop") "mica")
    (expect-visible (text "Shell: Expanded · Density: Standard"))
    (expect-visible (text "Subtree Density Scope"))
    (expect-visible (text "Compact scope (28 DIP)"))
    (expect-visible (text "Standard scope (32 DIP)"))
    (expect-visible (text "Comfortable scope (40 DIP)"))
    (expect-visible (text "Advanced Custom Control"))

    ; Exercise the custom control authored on Advanced.{Primitives, Tokens, Overlay}
    (expect-visible (text "Opened: 0x"))
    (click (test-id "advanced-token-btn"))
    (expect-visible (text "Opened: 1x"))

    ; Switch live window density across Compact, Comfortable, and Standard
    (select (combo-box "Density") "compact")
    (expect-selection (combo-box "Density") "compact")
    (expect-visible (text "Shell: Expanded · Density: Compact"))
    (screenshot "responsive-compact-density")

    (select (combo-box "Density") "comfortable")
    (expect-selection (combo-box "Density") "comfortable")
    (expect-visible (text "Shell: Expanded · Density: Comfortable"))

    (select (combo-box "Density") "compact")

    ; Resize across WinUI 3 breakpoints: Medium (48 DIP icon rail) -> Compact (minimal drawer) -> Expanded
    (resize-window 800 700)
    (expect-visible (text "Shell: Medium · Density: Compact"))
    (screenshot "responsive-medium-rail")

    (resize-window 520 700)
    (expect-visible (text "Shell: Compact · Density: Compact"))
    (screenshot "responsive-minimal-compact")

    (resize-window 1120 740)
    (expect-visible (text "Shell: Expanded · Density: Compact"))))
