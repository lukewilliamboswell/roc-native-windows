(test "chart-crosshair-step"
  (setup (local-storage "bench-scenario" "chart-crosshair-step") (local-storage "bench-size" "60"))
  (steps
    (await-work)
    (click (button "Tick 15"))
    (expect-visible (text "Crosshair at 15"))
    (click (button "Tick 45"))
    (expect-visible (text "Crosshair at 45"))
    (click (button "Clear crosshair"))
    (expect-visible (text "No crosshair"))))
