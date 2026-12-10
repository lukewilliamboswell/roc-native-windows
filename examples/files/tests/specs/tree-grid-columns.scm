(test "switch grouped queue to 4-column TreeGrid and print scene preview"
  (setup (window-size 920 660))
  (steps
    (files "tests/fixtures/hello.txt" "tests/fixtures/second/hello.txt" "tests/fixtures/field-guide.md")
    (await-work)
    (expect-visible (text "Queue size: 72 B"))
    (toggle (checkbox "Group by file type"))
    (toggle (checkbox "TreeGrid columns"))
    (expect-visible (test-id "picked-files-tree-grid"))
    (stub-print ok 1)
    (click (button "Print Preview"))
    (expect-printed "File Inspection" 1 1)
    (expect-visible (text "Printed 1 page (1 copy)."))))
