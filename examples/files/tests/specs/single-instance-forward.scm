(test "second-instance launch files append into the running queue and select the forwarded file"
  (setup
    (launch-file "tests/fixtures/hello.txt"))
  (steps
    (await-work)
    (expect-selection (list-box "Picked files") "1")
    (expect-text (text-area "Contents") "hello\n  from a fixture\n")
    (second-instance "tests/fixtures/field-guide.md")
    (await-work)
    (expect-selection (list-box "Picked files") "2")
    (expect-visible (text "field-guide.md"))
    (expect-text (text-area "Contents") "# Field guide\n  Keep the markdown preview.\n")))
