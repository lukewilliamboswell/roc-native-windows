(test "selections drive one appearance"
  (setup (window-size 1040 780))
  (steps
    (expect-selection (radio-group "Mode") "system")
    (expect-selection (combo-box "Theme") "fluent")
    (expect-checked (toggle-switch "Accent title bar") false)
    (expect-checked (toggle-switch "Custom palette") true)
    (expect-checked (toggle-switch "Custom accent") false)
    (expect-disabled (slider "Accent hue") true)
    (select (radio-group "Mode") "dark")
    (select (combo-box "Theme") "darkroom")
    (expect-visible (text "Graphite and a safelight orange, from Files."))
    (toggle (toggle-switch "Accent title bar"))
    (toggle (toggle-switch "Custom palette"))
    (expect-checked (toggle-switch "Accent title bar") true)
    (expect-checked (toggle-switch "Custom palette") false)
    (toggle (toggle-switch "Custom accent"))
    (expect-disabled (slider "Accent hue") false)
    (set-slider (slider "Accent hue") 120)
    ; A hue tick recolours all tokenized controls in place via `SceneTokens`
    ; on the single DirectComposition surface with zero `roc-system-facts`
    ; turns (`roc-turn = 1` for the slider change itself), zero legacy child
    ; sync/style/layout/invalidate work, and one DWM caption colour update
    ; (before single-surface cutover: sync-visit<=14 style-visit<=127
    ; invalidate<=24; before incremental sync: sync-visit=90 layout-visit=65
    ; arrange=1 plan-visit=105 dwm-set=2).
    (expect-work
      (measure-text = 0)
      (sync-visit = 0)
      (style-visit = 0)
      (layout-visit = 0)
      (arrange = 0)
      (plan-visit = 0)
      (invalidate = 0)
      (invalidate-erase = 0)
      (redraw = 0)
      (frame-changed = 0)
      (set-window-pos = 0)
      (set-scroll-info = 0)
      (set-text = 0)
      (roc-turn = 1)
      (scene-upload >= 1)
      (dwm-set <= 1))
    (expect-slider (slider "Accent hue") 120)
    (expect-selection (radio-group "Mode") "dark")
    (expect-selection (combo-box "Theme") "darkroom")))
