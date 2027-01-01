// Replays the recorded transitions of one capture through the rules of frame_records.
// scripts/src/Validate.roc puts the recording in place of each `recorded_`
// value of the parsed form. The first row restores a snapshot.
module frame_records_capture {
  import frame_records_rules(FRAMES = recorded_FRAMES) as rules from "../frame_records"

  type Row = { name: str, args: List[int] }

  pure val recorded_FRAMES: int = 1
  pure val recorded_rows: List[Row] = List()

  action replay(row: Row): bool =
    if (row.name == "restore") rules::restore(row.args)
    else if (row.name == "checkpoint") rules::checkpoint
    else if (row.name == "matches") all { rules::matches(row.args), rules::checkpoint }
    else if (row.name == "frame") rules::capture_frame(row.args)
    else if (row.name == "skippedFrame") rules::capture_skippedFrame(row.args)
    else if (row.name == "noDrawable") rules::capture_noDrawable(row.args)
    else if (row.name == "presentedPosted") rules::capture_presentedPosted(row.args)
    else if (row.name == "gpuPosted") rules::capture_gpuPosted(row.args)
    else if (row.name == "presented") rules::capture_presented(row.args)
    else if (row.name == "gpu") rules::capture_gpu(row.args)
    else if (row.name == "retire") rules::capture_retire(row.args)
    else if (row.name == "stop") rules::capture_stop(row.args)
    else all { false, rules::checkpoint }

  run captureTest = rules::restore(recorded_rows[0].args)
    .then((recorded_rows.length() - 1).reps(i => replay(recorded_rows[i + 1])))
}
