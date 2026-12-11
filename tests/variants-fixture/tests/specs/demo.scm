; Record with the development variant:
;   roc ../../cli/windows.roc -- record --config dev tests/specs/demo.scm
(demo "Inspect the development build variant"
  (setup (window-size 520 380))
  (steps
    (wait 450)
    (expect-visible (text "Development build"))
    (expect-visible (text "Service: http://127.0.0.1:48080/dev-api"))
    (expect-visible (text "Development build active"))
    (expect-visible (text "Debug panel"))
    (wait 900)))
