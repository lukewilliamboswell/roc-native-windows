(test "cold launch files seed the queue and preview the first file"
  (setup
    (launch-file "tests/fixtures/hello.txt")
    (launch-file "tests/fixtures/field-guide.md"))
  (steps
    (await-work)
    (expect-selection (list-box "Picked files") "1")
    (expect-visible (text "hello.txt"))
    (expect-text (text-area "Contents") "hello\n  from a fixture\n")
    (select (list-box "Picked files") "2")
    (await-work)
    (expect-visible (text "field-guide.md"))
    (expect-text (text-area "Contents") "# Field guide\n  Keep the markdown preview.\n")))
