# Database Browser

Run `roc run windows dev` from this directory on Windows.
The browser opens `assets/sample.db` through `Files.open_asset` and
`Sqlite.open_readonly_file!`. The sample tracks 50,000 requests across four
projects. To recreate it, run `tools/sample.sql` against an empty SQLite file.

## Inspect a database

Expand **events** to see column types and the index. Select a table or view to
run a quoted SELECT. Use **Next** for the next 500 rows, or drag a column
divider to widen a field. Each page reruns the statement, skipping earlier
rows before copying cells into Roc. Add an ORDER BY on a unique key for
stable ordering. If another process changes the database, pages may differ.

Choose **Typed values** and run the query. The parameter field binds one
value at `?1`. Type a number or `NULL`, prefix text with a colon to preserve
leading zeros, or clear the field for a statement with no parameters.
**Export CSV** saves the displayed page, including columns outside the
six-column window. The export uses the grid's text representations of
NULL and hexadecimal blobs.

**Slow recursive query** makes it easy to exercise **Cancel**. The browser
moves a connection between jobs. Cancelling drops the connection, so the
next run opens a fresh one. A query times out after one minute.

**Open .db File...** accepts other SQLite databases. To inspect another
app, run `roc run windows dev --observe=build/session.db` in that app’s
directory and close it before opening `build/session.db`. Try one SELECT from
[`observatory/queries`](../../observatory/queries). Windows supplies the
SQLite version, so available functions can differ between machines.

## Save a query

**Save query** stores the SQL and binding together in the app's writable
`queries.db` under local application data. It never executes the draft in
that database. Reopen the app and select **Saved Queries** to load or remove
a statement. Avoid saving secrets.

## Test

Run `roc run windows test` here on Windows. The native scenario uses the packaged sample
and saves queries under the scenario's temporary directory. The pure Roc
target in `tests/star/correctness.roc` checks identifier quoting, parameter
binding and hexadecimal output with roc-star.
