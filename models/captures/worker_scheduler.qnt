// Replays the recorded transitions of one capture through the rules of worker_scheduler.
// scripts/src/Validate.roc puts the recording in place of each `recorded_`
// value of the parsed form. The first row restores a snapshot.
module worker_scheduler_capture {
  import worker_scheduler_rules as rules from "../worker_scheduler"

  type Row = { name: str, args: List[int] }

  pure val recorded_rows: List[Row] = List()

  action replay(row: Row): bool =
    if (row.name == "restore") rules::restore(row.args)
    else if (row.name == "checkpoint") rules::checkpoint
    else if (row.name == "matches") all { rules::matches(row.args), rules::checkpoint }
    else if (row.name == "request") rules::capture_request(row.args)
    else if (row.name == "requestRefused") rules::capture_requestRefused(row.args)
    else if (row.name == "gate") rules::capture_gate(row.args)
    else if (row.name == "finish") rules::capture_finish(row.args)
    else all { false, rules::checkpoint }

  run captureTest = rules::restore(recorded_rows[0].args)
    .then((recorded_rows.length() - 1).reps(i => replay(recorded_rows[i + 1])))
}
