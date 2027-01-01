// Replays the recorded transitions of one capture through the rules of stream_delivery.
// scripts/src/Validate.roc puts the recording in place of each `recorded_`
// value of the parsed form. The first row restores a snapshot.
module stream_delivery_capture {
  import stream_delivery_rules(MOST = recorded_MOST, MOST_BYTES = recorded_MOST_BYTES) as rules from "../stream_delivery"

  type Row = { name: str, args: List[int] }

  pure val recorded_MOST: int = 1
  pure val recorded_MOST_BYTES: int = 1
  pure val recorded_rows: List[Row] = List()

  action replay(row: Row): bool =
    if (row.name == "restore") rules::restore(row.args)
    else if (row.name == "checkpoint") rules::checkpoint
    else if (row.name == "matches") all { rules::matches(row.args), rules::checkpoint }
    else if (row.name == "full") rules::capture_full(row.args)
    else if (row.name == "take") rules::capture_take(row.args)
    else if (row.name == "finishReading") rules::capture_finishReading(row.args)
    else if (row.name == "close") rules::capture_close(row.args)
    else all { false, rules::checkpoint }

  run captureTest = rules::restore(recorded_rows[0].args)
    .then((recorded_rows.length() - 1).reps(i => replay(recorded_rows[i + 1])))
}
