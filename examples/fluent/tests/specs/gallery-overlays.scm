(test "command palette, inspector drawer, tray, document tabs, skeleton, empty state, toasts, and content dialog"
  (setup (window-size 1120 740))
  (steps
    (select (combo-box "Mode") "light")
    (select (combo-box "Theme") "default")
    (expect-tray-tooltip "Fluent 2 Gallery — Windows 11 Default")

    ; CommandPalette dialog opened from CommandBar
    (click (button "Command Palette"))
    (expect-visible (dialog "Command Palette"))
    (fill (within (dialog "Command Palette") (text-field "Command palette search")) "Graphics")
    (expect-text (within (dialog "Command Palette") (text-field "Command palette search")) "Graphics")
    (screenshot (dialog "Command Palette") "palette-light")
    (dismiss (dialog "Command Palette"))

    (select (combo-box "Mode") "dark")
    (select (combo-box "Theme") "iris")
    (click (button "Command Palette"))
    (fill (within (dialog "Command Palette") (text-field "Command palette search")) "Graphics")
    (expect-text (within (dialog "Command Palette") (text-field "Command palette search")) "Graphics")
    (screenshot (dialog "Command Palette") "palette-dark")
    (dismiss (dialog "Command Palette"))
    (expect-absent (dialog "Command Palette"))

    (select (combo-box "Theme") "default")
    (select (combo-box "Mode") "light")

    ; Theme Inspector slide-over Drawer with PropertyGrid & placement
    (click (button "Inspector"))
    (expect-visible (button "Close inspector"))
    (expect-visible (text "#0078D4"))
    (expect-visible (text "Tray icon ready"))
    (click (button "Push status toast"))
    (click (button "Close inspector"))
    (expect-absent (button "Close inspector"))

    ; System tray click toggles inspector cleanly
    (tray-click)
    (expect-visible (text "Toggled inspector from tray"))
    (click (button "Close inspector"))

    ; Layout & Navigation: Dashboard KPI cards + Document tabs
    (select (list-box "Categories") "layout")
    (expect-visible (text "Dashboard KPI Cards, Stat Strip & Gauges"))
    (select (tabs "Document workspace") "doc-shell")
    (expect-visible (text "Shell.roc: Adaptive NavigationView & BreadcrumbBar configuration."))

    ; Status & Overlays: Skeleton, EmptyState, Toasts, Assertive Alert, TeachingTip, and ContentDialog
    (select (list-box "Categories") "status-overlays")
    (expect-visible (text "Skeleton Loading States"))
    (expect-visible (text "Empty State Surface"))
    (click (button "Push Success Toast"))
    (expect-visible (text "Pushed passive Success toast."))
    (click (button "Trigger Critical Alert"))
    (expect-visible (text "Alert: Contrast check failed on custom override."))
    (click (button "Toggle TeachingTip"))
    (expect-visible (text "Opened TeachingTip."))
    (click (button "Toggle TeachingTip"))
    (expect-visible (text "Closed TeachingTip."))
    (click (button "Open ContentDialog"))
    (expect-visible (dialog "Apply Fluent 2 preset"))
    (click (within (dialog "Apply Fluent 2 preset") (button "Apply preset")))
    (expect-absent (dialog "Apply Fluent 2 preset"))
    (expect-visible (text "Applied Fluent 2 preset from ContentDialog."))))
