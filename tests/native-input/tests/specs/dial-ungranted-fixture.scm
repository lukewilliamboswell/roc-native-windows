(test "a fixture cannot grant: a scripted endpoint the app was not granted is still refused"
  (setup
    (tcp-fixture "denied.test" 7 "tests/fixtures/echo.tcp"))
  (steps
    (click (button "Dial"))
    (await-work)
    (expect-visible (text "Dialled Unavailable(160), NotPermitted"))))
