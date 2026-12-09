(test "a progress ring sweeps for progress and spins while busy"
  (setup (window-size 1040 780))
  (steps
    (select (tabs "Sample pages") "components")
    (expect-progress (progress-ring "Theme sync") (determinate 3 4))
    (toggle (toggle-switch "Sync themes"))
    (expect-checked (toggle-switch "Sync themes") true)
    (expect-progress (progress-ring "Theme sync") indeterminate)
    (toggle (toggle-switch "Sync themes"))
    (expect-progress (progress-ring "Theme sync") (determinate 3 4))))
