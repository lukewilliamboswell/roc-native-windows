// Replays the recorded transitions of one capture through the rules of effect_records.
// scripts/src/Validate.roc puts the recording in place of each `recorded_`
// value of the parsed form. The first row restores a snapshot.
module effect_records_capture {
  import effect_records_rules(IDS = recorded_IDS) as rules from "../effect_records"

  type Row = { name: str, args: List[int] }

  pure val recorded_IDS: int = 1
  pure val recorded_rows: List[Row] = List()

  action replay(row: Row): bool =
    if (row.name == "restore") rules::restore(row.args)
    else if (row.name == "checkpoint") rules::checkpoint
    else if (row.name == "matches") all { rules::matches(row.args), rules::checkpoint }
    else if (row.name == "wait") rules::capture_wait(row.args)
    else if (row.name == "effect") rules::capture_effect(row.args)
    else if (row.name == "startWork") rules::capture_startWork(row.args)
    else if (row.name == "post") rules::capture_post(row.args)
    else if (row.name == "progress") rules::capture_progress(row.args)
    else if (row.name == "resultPosted") rules::capture_resultPosted(row.args)
    else if (row.name == "resultDelivered") rules::capture_resultDelivered(row.args)
    else if (row.name == "finishHttp") rules::capture_finishHttp(row.args)
    else if (row.name == "complete") rules::capture_complete(row.args)
    else if (row.name == "workerReplied") rules::capture_workerReplied(row.args)
    else if (row.name == "timedOut") rules::capture_timedOut(row.args)
    else if (row.name == "cancelEffect") rules::capture_cancelEffect(row.args)
    else if (row.name == "teardownEffects") rules::capture_teardownEffects(row.args)
    else if (row.name == "send") rules::capture_send(row.args)
    else all { false, rules::checkpoint }

  run captureTest = rules::restore(recorded_rows[0].args)
    .then((recorded_rows.length() - 1).reps(i => replay(recorded_rows[i + 1])))
}
