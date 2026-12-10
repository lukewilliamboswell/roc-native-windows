(test "live window density switcher, subtree density scopes, and responsive breakpoints work together"
  (setup (window-size 1040 780))
  (steps
    (expect-selection (radio-group "Density") "standard")
    (expect-visible (text "Subtree Density Scope Comparison"))
    (expect-visible (text "Compact scope"))
    (expect-visible (text "Standard scope"))
    (expect-visible (text "Comfortable scope"))
    (expect-visible (text "Choose a mode, theme, and density. Viewport: Expanded (1008-1439 DIP) · Window density: Standard."))

    (select (radio-group "Density") "compact")
    (expect-selection (radio-group "Density") "compact")
    (expect-visible (text "Choose a mode, theme, and density. Viewport: Expanded (1008-1439 DIP) · Window density: Compact."))

    (select (radio-group "Density") "comfortable")
    (expect-selection (radio-group "Density") "comfortable")
    (expect-visible (text "Choose a mode, theme, and density. Viewport: Expanded (1008-1439 DIP) · Window density: Comfortable."))

    (resize-window 800 780)
    (expect-visible (text "Choose a mode, theme, and density. Viewport: Medium (640-1007 DIP) · Window density: Comfortable."))

    (resize-window 520 780)
    (expect-visible (text "Choose a mode, theme, and density. Viewport: Compact (< 640 DIP) · Window density: Comfortable."))))
