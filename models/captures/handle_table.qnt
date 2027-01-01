// Replays the recorded transitions of one capture through the rules of handle_table.
// scripts/src/Validate.roc puts the recording in place of each `recorded_`
// value of the parsed form. The first row restores a snapshot.
module handle_table_capture {
  // Windows `host-handles` kinds: 1 files, 2 probe, 9 test, 24 tcp, 40 process,
  // 80 audio, 82 serial, 83 hid, 84 sqlite, 85 pty, 87..91, 250..251 test.
  import handle_table_rules(
    CAPACITY = recorded_CAPACITY,
    LIMITS = Map(
      1 -> recorded_CAPACITY,
      2 -> recorded_CAPACITY,
      9 -> recorded_CAPACITY,
      24 -> recorded_CAPACITY,
      40 -> recorded_CAPACITY,
      80 -> recorded_CAPACITY,
      82 -> recorded_CAPACITY,
      83 -> recorded_CAPACITY,
      84 -> recorded_CAPACITY,
      85 -> recorded_CAPACITY,
      87 -> recorded_CAPACITY,
      88 -> recorded_CAPACITY,
      89 -> recorded_CAPACITY,
      90 -> recorded_CAPACITY,
      91 -> recorded_CAPACITY,
      250 -> recorded_CAPACITY,
      251 -> recorded_CAPACITY
    ),
    APP_LIMITS = Map(),
    MOVES = Set(2, 9, 24, 40, 80, 82, 83, 84, 85, 87, 90, 91, 250),
    STAYS = Set()
  ) as rules from "../handle_table"

  type Row = { name: str, args: List[int] }

  pure val recorded_CAPACITY: int = 1
  pure val recorded_rows: List[Row] = List()

  action replay(row: Row): bool =
    if (row.name == "restore") rules::restore(row.args)
    else if (row.name == "checkpoint") rules::checkpoint
    else if (row.name == "matches") all { rules::matches(row.args), rules::checkpoint }
    else if (row.name == "mint") rules::capture_mint(row.args)
    else if (row.name == "route") rules::capture_route(row.args)
    else if (row.name == "held") rules::capture_held(row.args)
    else if (row.name == "update") rules::capture_update(row.args)
    else if (row.name == "drainReleased") rules::capture_drainReleased(row.args)
    else if (row.name == "releaseUnsent") rules::capture_releaseUnsent(row.args)
    else if (row.name == "mintRefused") rules::capture_mintRefused(row.args)
    else if (row.name == "pin") rules::capture_pin(row.args)
    else if (row.name == "unpin") rules::capture_unpin(row.args)
    else if (row.name == "closeDropped") rules::capture_closeDropped(row.args)
    else if (row.name == "send") rules::capture_send(row.args)
    else if (row.name == "sendRefused") rules::capture_sendRefused(row.args)
    else if (row.name == "receive") rules::capture_receive(row.args)
    else if (row.name == "receiveRefused") rules::capture_receiveRefused(row.args)
    else if (row.name == "discard") rules::capture_discard(row.args)
    else all { false, rules::checkpoint }

  run captureTest = rules::restore(recorded_rows[0].args)
    .then((recorded_rows.length() - 1).reps(i => replay(recorded_rows[i + 1])))
}
