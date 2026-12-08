; Specs build the committed release variant, the launcher's default.
(test "a release build shows its service and no debug panel"
  (steps
    (expect-visible (text "Release build"))
    (expect-visible (text "Service: https://service.example.com/v1"))
    (expect-absent (text "Debug panel"))))
