(test "refuse an origin the app did not grant, even in a scenario with virtual HTTP"
  (steps
    (fill (text-field "URL") "https://undeclared.example.test/guide")
    (click (button "Fetch"))
    (expect-visible (text "Network error: HTTP origin is not granted in this app's Win.Features.http"))
    (expect-pending-effects 0)
    (expect-progress (progress-bar "Request progress") idle)))
