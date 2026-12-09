; Windows PowerShell runs the bundled script by its packaged path, and the
; page lists what it printed.
(test "run the bundled PowerShell script"
  (setup
    (process-fixture "powershell.exe" "tests/fixtures/report.run"))
  (steps
    (click (button "Run script"))
    (await-work)
    (expect-visible (text "The script printed 6 lines."))
    (expect-visible (text "Windows: 10.0 build 26100"))
    (expect-visible (text "Architecture: AMD64"))
    (expect-visible (text "Uptime: 3d 4h"))))
