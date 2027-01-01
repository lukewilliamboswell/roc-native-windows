// Replays which jobs had a thread in one capture through the rules of worker_turns.
// scripts/src/Validate.roc puts the recording in place of each `recorded_`
// value of the parsed form. The first row restores a snapshot.
module worker_turns_capture {
  import worker_turns_rules(LIMIT = recorded_LIMIT, SLICES = recorded_SLICES) as rules from "../worker_turns"

  type Row = { name: str, args: List[int] }

  pure val recorded_LIMIT: int = 1
  pure val recorded_SLICES: int = 1
  pure val recorded_rows: List[Row] = List()

  action replay(row: Row): bool =
    if (row.name == "restore") rules::restore(row.args)
    else if (row.name == "checkpoint") rules::checkpoint
    else if (row.name == "matches") all { rules::matches(row.args), rules::checkpoint }
    else if (row.name == "enter") rules::capture_enter(row.args)
    else if (row.name == "leave") rules::capture_leave(row.args)
    else if (row.name == "over") rules::capture_over(row.args)
    else if (row.name == "gave") rules::capture_gave(row.args)
    else if (row.name == "lend") rules::capture_lend(row.args)
    else if (row.name == "stop") rules::capture_stop(row.args)
    else if (row.name == "first") rules::capture_first(row.args)
    else if (row.name == "given") rules::capture_given(row.args)
    else if (row.name == "asked") rules::capture_asked(row.args)
    else if (row.name == "dealt") rules::capture_dealt(row.args)
    else all { false, rules::checkpoint }

  run captureTest = rules::restore(recorded_rows[0].args)
    .then((recorded_rows.length() - 1).reps(i => replay(recorded_rows[i + 1])))
}
