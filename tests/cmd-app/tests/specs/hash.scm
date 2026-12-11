; certutil hashes the picked file, which reaches it by path.
(test "hash a picked file with certutil"
  (setup
    (process-fixture "certutil.exe" "tests/fixtures/certutil.run"))
  (steps
    (files "tests/fixtures/notes.txt")
    (await-work)
    (expect-visible (text "SHA-256 of notes.txt"))
    (expect-visible (text "a2b20a605618c48111efdf53a49ac095aada5914991e50b6c19e3ed31f945b78"))))
