(test "a spec opens no real socket: the grant first, then the simulation"
  (steps
    (click (button "Dial"))
    (await-work)
    (expect-visible (text "Dialled Unavailable(160), NotPermitted"))))
