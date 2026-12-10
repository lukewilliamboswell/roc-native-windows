(test "cold launch url and files plus warm second-instance forwarding"
  (setup
    (launch-url "rnw-test://doc/42")
    (launch-file "tests/fixtures/sample.txt"))
  (steps
    (expect-text (test-id "boot-url") "rnw-test://doc/42")
    (expect-text (test-id "boot-files") "1:sample.txt:refused=0")
    (second-instance "rnw-test://doc/99" "tests/fixtures/sample.txt" "https://blocked.example/x")
    (expect-text (test-id "warm-url") "rnw-test://doc/99")
    (expect-text (test-id "warm-files") "1:sample.txt:refused=0")))
