(test "a process fixture cannot grant Cmd"
  (setup
    (process-fixture "tool" "tests/fixtures/tool.run"))
  (steps
    (click (button "Run"))
    (await-work)
    (expect-visible (text "NotPermitted"))))
