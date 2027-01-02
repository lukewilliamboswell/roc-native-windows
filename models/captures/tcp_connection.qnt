// Replays the recorded steps of one connection through the rules of tcp_connection.
// scripts/src/Validate.roc puts the recording in place of each `recorded_`
// value of the parsed form. The first row restores a snapshot.
module tcp_connection_capture {
  import tcp_connection_rules(PIECE = recorded_PIECE, LINE = recorded_LINE) as rules from "../tcp_connection"

  type Row = { name: str, args: List[int] }

  pure val recorded_PIECE: int = 1
  pure val recorded_LINE: int = 1
  pure val recorded_rows: List[Row] = List()

  action replay(row: Row): bool =
    if (row.name == "restore") rules::restore(row.args)
    else if (row.name == "checkpoint") rules::checkpoint
    else if (row.name == "matches") all { rules::matches(row.args), rules::checkpoint }
    else if (row.name == "read") rules::capture_read(row.args)
    else if (row.name == "lines") rules::capture_lines(row.args)
    else if (row.name == "line") rules::capture_line(row.args)
    else if (row.name == "write") rules::capture_write(row.args)
    else if (row.name == "received") rules::capture_received(row.args)
    else if (row.name == "sent") rules::capture_sent(row.args)
    else if (row.name == "fails") rules::capture_fails(row.args)
    else if (row.name == "stalls") rules::capture_stalls(row.args)
    else if (row.name == "close") rules::capture_close(row.args)
    else all { false, rules::checkpoint }

  run captureTest = rules::restore(recorded_rows[0].args)
    .then((recorded_rows.length() - 1).reps(i => replay(recorded_rows[i + 1])))
}
