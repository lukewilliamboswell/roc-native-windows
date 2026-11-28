(test "preview controls keep their own state"
  (setup (window-size 1040 780))
  (steps
    (expect-checked (checkbox "Show file previews") true)
    (expect-checked (toggle-switch "Notifications") true)
    (toggle (toggle-switch "Notifications"))
    (expect-checked (toggle-switch "Notifications") false)
    (set-slider (slider "Volume") 80)
    ; A volume change repaints the slider and its progress bar only. The
    ; arrange that follows reuses every text measurement and measures each
    ; subtree once (it measured 219 texts in 164 layout visits before).
    (expect-work
      (invalidate <= 1)
      (invalidate-erase = 0)
      (redraw = 0)
      (set-window-pos = 0)
      (set-prop = 0)
      (dwm-set = 0)
      (repaint-message <= 5)
      (measure-text = 0)
      (layout-visit <= 65))
    (expect-progress (progress-bar "Volume level") (determinate 80 100))
    (expect-selection (list-box "Recent files") "report")
    (select (list-box "Recent files") "budget")
    (select (tabs "Sample pages") "about")
    (expect-visible (text "Tabs and lists take the window colours in both schemes."))
    (select (tabs "Sample pages") "recent")
    (expect-selection (list-box "Recent files") "budget")
    (select (combo-box "Theme") "terminal")
    (expect-checked (toggle-switch "Notifications") false)
    (expect-slider (slider "Volume") 80)))
