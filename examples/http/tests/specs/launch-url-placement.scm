(test "pre-fill URL from roc-http deep link and persist debounced window placement"
  (setup
    (launch-url "roc-http://inspect?url=https://example.test/deep-linked"))
  (steps
    (expect-text (text-field "URL") "https://example.test/deep-linked")
    (move-window 140 90)
    (resize-window 760 620)
    (advance-time 300)
    (expect-text (test-id "window-placement") "140,90,760x620,normal")))
