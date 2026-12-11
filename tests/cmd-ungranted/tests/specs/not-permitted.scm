(test "workers and fixtures cannot grant process, device, database, telemetry or audio access"
  (setup
    (process-fixture "tool" "tests/fixtures/tool.run"))
  (steps
    (click (button "Run"))
    (await-work)
    (expect-visible (text "Telemetry NotGranted"))
    (expect-visible (text "Audio NotGranted"))
    (expect-visible (text "Serial NotGranted, HID NotGranted"))
    (expect-visible (text "SQLite NotGranted, PCM NotGranted"))
    (expect-visible (text "Cmd NotGranted, Pty NotGranted"))))
