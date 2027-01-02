// Replays the recorded transitions of one capture through the rules of worker_pool.
// scripts/src/Validate.roc puts the recording in place of each `recorded_`
// value of the parsed form. The first row restores a snapshot.
module worker_pool_capture {
  import worker_pool_rules(LIMIT = recorded_LIMIT) as rules from "../worker_pool"

  type Row = { name: str, args: List[int] }

  pure val recorded_LIMIT: int = 1
  pure val recorded_rows: List[Row] = List()

  action replay(row: Row): bool =
    if (row.name == "restore") rules::restore(row.args)
    else if (row.name == "checkpoint") rules::checkpoint
    else if (row.name == "matches") all { rules::matches(row.args), rules::checkpoint }
    else if (row.name == "submit") rules::capture_submit(row.args)
    else if (row.name == "pump") rules::capture_pump(row.args)
    else if (row.name == "answered") rules::capture_answered(row.args)
    else if (row.name == "forgot") rules::capture_forgot(row.args)
    else if (row.name == "cancel") rules::capture_cancel(row.args)
    else if (row.name == "timedOut") rules::capture_timedOut(row.args)
    else if (row.name == "goFirst") rules::capture_goFirst(row.args)
    else if (row.name == "quit") rules::capture_quit(row.args)
    else if (row.name == "overran") rules::capture_overran(row.args)
    else if (row.name == "parked") rules::capture_parked(row.args)
    else if (row.name == "resumed") rules::capture_resumed(row.args)
    else if (row.name == "past") rules::capture_past(row.args)
    else if (row.name == "left") rules::capture_left(row.args)
    else if (row.name == "release") rules::capture_release(row.args)
    else if (row.name == "teardown") rules::capture_teardown(row.args)
    else all { false, rules::checkpoint }

  run captureTest = rules::restore(recorded_rows[0].args)
    .then((recorded_rows.length() - 1).reps(i => replay(recorded_rows[i + 1])))
}
