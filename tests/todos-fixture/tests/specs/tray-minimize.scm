(test "minimize to system tray, replay icon on Explorer restart, and restore on click"
  (steps
    (expect-window-visible)
    (expect-tray-tooltip "To-do list (0 open)")
    (fill (text-field "New to-do") "Tray task")
    (click (button "Add"))
    (expect-tray-tooltip "To-do list (1 open)")
    (set-window-mode minimized)
    (expect-window-hidden)
    (tray-restart-explorer)
    (tray-click)
    (expect-window-visible)))
