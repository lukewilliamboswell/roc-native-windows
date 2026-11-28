(test "preview controls keep their own state"
  (setup (window-size 1040 780))
  (steps
    (expect-checked (checkbox "Show file previews") true)
    (expect-checked (toggle-switch "Notifications") true)
    (toggle (toggle-switch "Notifications"))
    (expect-checked (toggle-switch "Notifications") false)
    (set-slider (slider "Volume") 80)
    ; A volume change syncs and restyles the slider and its progress bar
    ; only, and lays nothing out: neither changes size. Before incremental
    ; sync every tick visited the whole window: sync-visit=90
    ; style-visit=105 layout-visit=65 arrange=1 collection-scan=20.
    (expect-work
      (invalidate <= 1)
      (invalidate-erase = 0)
      (redraw = 0)
      (set-window-pos = 0)
      (set-prop = 0)
      (dwm-set = 0)
      (repaint-message <= 5)
      (measure-text = 0)
      (sync-visit <= 2)
      (style-visit <= 2)
      (layout-visit = 0)
      (arrange = 0)
      (collection-scan = 0))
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
