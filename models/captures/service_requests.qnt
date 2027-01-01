// Replays the recorded transitions of one capture through the rules of service_requests.
// scripts/src/Validate.roc puts the recording in place of each `recorded_`
// value of the parsed form. The first row restores a snapshot.
module service_requests_capture {
  import service_requests_rules(SITES = recorded_SITES, POSTED_BOUND = recorded_POSTED_BOUND) as rules from "../service_requests"

  type Row = { name: str, args: List[int] }

  pure val recorded_SITES: int = 1
  pure val recorded_POSTED_BOUND: int = 1
  pure val recorded_rows: List[Row] = List()

  action replay(row: Row): bool =
    if (row.name == "restore") rules::restore(row.args)
    else if (row.name == "checkpoint") rules::checkpoint
    else if (row.name == "matches") all { rules::matches(row.args), rules::checkpoint }
    else if (row.name == "deny") rules::capture_deny(row.args)
    else if (row.name == "denialDelivered") rules::capture_denialDelivered(row.args)
    else if (row.name == "turn") rules::capture_turn(row.args)
    else if (row.name == "effect") rules::capture_effect(row.args)
    else if (row.name == "cancelEffect") rules::capture_cancelEffect(row.args)
    else if (row.name == "teardownEffects") rules::capture_teardownEffects(row.args)
    else if (row.name == "progressPosted") rules::capture_progressPosted(row.args)
    else if (row.name == "finishHttpPosted") rules::capture_finishHttpPosted(row.args)
    else if (row.name == "deliverWorkPosted") rules::capture_deliverWorkPosted(row.args)
    else if (row.name == "fileAnswerPosted") rules::capture_fileAnswerPosted(row.args)
    else if (row.name == "storageAnswerPosted") rules::capture_storageAnswerPosted(row.args)
    else if (row.name == "progress") rules::capture_progress(row.args)
    else if (row.name == "finishHttp") rules::capture_finishHttp(row.args)
    else if (row.name == "expireHttp") rules::capture_expireHttp(row.args)
    else if (row.name == "deliverWork") rules::capture_deliverWork(row.args)
    else if (row.name == "fileAnswer") rules::capture_fileAnswer(row.args)
    else if (row.name == "storageAnswer") rules::capture_storageAnswer(row.args)
    else if (row.name == "fire") rules::capture_fire(row.args)
    else if (row.name == "answer") rules::capture_answer(row.args)
    else all { false, rules::checkpoint }

  run captureTest = rules::restore(recorded_rows[0].args)
    .then((recorded_rows.length() - 1).reps(i => replay(recorded_rows[i + 1])))
}
