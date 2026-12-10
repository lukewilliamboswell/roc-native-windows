(test "map-100k-table-twin-sync"
  (setup (local-storage "bench-scenario" "map-100k-table-twin-sync") (local-storage "bench-size" "1000"))
  (steps
    (await-work)
    (select-row (list-view "Map twin rows") "0")
    (expect-row-selected (list-view "Map twin rows") "0")
    (select-row (list-view "Map twin rows") "1")
    (expect-row-selected (list-view "Map twin rows") "1")
    (await-work)))
