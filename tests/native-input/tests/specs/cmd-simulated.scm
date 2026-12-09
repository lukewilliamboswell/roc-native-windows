(test "a simulated program gets exactly its arguments and exits non-zero"
  (setup
    (process-fixture "cmd.exe" "tests/fixtures/cmd.run"))
  (steps
    (click (button "Run"))
    (await-work)
    (expect-visible (text "Exited 7 saying ran; lines one, two; waited 0"))))
