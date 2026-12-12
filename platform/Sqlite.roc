import engine.EngineHost
import engine.WireCodec
import Engine
import FileInternal
import Files
import FilesInternal
import HandleWire
import ServiceWire
import SqliteHost

## **When to use:** Run parameterized SQL or inspect a database with
## the SQLite version supplied by Windows.
##
## **Where to start:** Add `Grants.sqlite` and `Grants.workers`, then
## call `Sqlite.open_memory!` in a worker task. Send a database
## handle to one job at a time. Its last owner closes it on drop.
Sqlite := [].{

	## SQL values retain their storage class, including empty blobs and NULL.
	Cell : [Null, Int(I64), Real(F64), Text(Str), Blob(List(U8))]

	## A row has one cell per column, in SELECT order. Truncated means at
	## least one further row exists. Use ORDER BY for stable pages.
	QueryResult : { columns : List(Str), rows : List(List(Cell)), completeness : [Complete, Truncated] }

	## Skip the first `skip_rows` rows before applying `max_rows`. The host
	## stops at 100,000 returned rows or 16 MiB of encoded results.
	QueryProps := { sql : Str, params : List(Cell) ?? [], max_rows : U32 ?? 10_000, skip_rows : U64 ?? 0 }

	## Bind one value per SQLite parameter index, starting at ?1.
	ExecuteProps := { sql : Str, params : List(Cell) ?? [] }

	## The last row ID belongs to the connection. It changes on an insert.
	Changes : { rows_affected : U64, last_insert_rowid : I64 }

	## A whole disk file or folder is required for a file-backed database.
	## Unavailable includes the message from Windows or SQLite.
	OpenError : [NotGranted, WrongContext, InvalidName, InvalidFile, TooManyDatabases, Unavailable(Str)]

	## Closed includes a handle moved to another job. Sql carries SQLite's
	## diagnostic or the reason the host refused the statement.
	QueryError : [Closed, WrongContext, Sql(Str)]

	## Open the named database under the app's private db directory.
	## The host appends .db to the leaf name and creates the file if needed.
	open_app_db! : { name : Str } => Try(Db, OpenError)
	open_app_db! = |{ name }| open!(ServiceWire.put_str([1], name))

	## Read a complete file from a picker or a folder. Slices and temporary
	## worker buffers cannot serve as database files.
	open_readonly_file! : Engine.File => Try(Db, OpenError)
	open_readonly_file! = |file| {
		{ token, start, len } = FileInternal.file_ref(file)
		open!(ServiceWire.put_u64(ServiceWire.put_u64(ServiceWire.put_u64([2], token), start), len))
	}

	## Give the full leaf name, including its extension.
	FolderProps := { name : Str, mode : [ReadOnly, ReadWriteCreate] ?? ReadOnly }

	## Open a database in a chosen directory. ReadWriteCreate enables WAL.
	open_in_folder! : Files.Folder, FolderProps => Try(Db, OpenError)
	open_in_folder! = |folder, props| {
		mode = match props.mode {
			ReadOnly => 3
			ReadWriteCreate => 4
		}
		open!(ServiceWire.put_str(ServiceWire.put_u64([mode], FilesInternal.folder_token(folder)), props.name))
	}

	## Open a fresh private database that disappears on close.
	open_memory! : () => Try(Db, OpenError)
	open_memory! = || open!([0])

	## An open connection. A job can return it for another job to use.
	Db :: { handle : EngineHost.HostHandle }.{

		## Run one read-only statement and copy its rows.
		query! : Db, QueryProps => Try(QueryResult, QueryError)
		query! = |db, props| {
			request = statement(ServiceWire.put_u64(ServiceWire.put_u32([0], props.max_rows), props.skip_rows), { sql: props.sql, params: props.params })
			bytes = answer(SqliteHost.run!(db.handle.token(), request))?
			Ok(decode_rows(bytes) ?? crash "contract: malformed SQLite rows")
		}

		## Run one statement without result columns.
		execute! : Db, ExecuteProps => Try(Changes, QueryError)
		execute! = |db, props| {
			bytes = answer(SqliteHost.run!(db.handle.token(), statement([1], { sql: props.sql, params: props.params })))?
			Ok({
				rows_affected: ServiceWire.get_u64(bytes, 0) ?? crash "contract: missing SQLite row count",
				last_insert_rowid: ServiceWire.get_i64(bytes, 8) ?? crash "contract: missing SQLite row ID",
			})
		}

		## Commit when the callback succeeds and roll back on a user error.
		## Transactions cannot nest. A failed commit rolls back as well.
		transaction! : Db, (Db => Try(a, err)) => Try(a, [Db(QueryError), User(err)])
		transaction! = |db, run!| {
			_ = answer(SqliteHost.run!(db.handle.token(), [2])) ? |failure| Db(failure)
			match run!(db) {
				Ok(value) => {
					_ = answer(SqliteHost.run!(db.handle.token(), [3])) ? |failure| Db(failure)
					Ok(value)
				}
				Err(failure) => {
					_ = answer(SqliteHost.run!(db.handle.token(), [4])) ? |rollback| Db(rollback)
					Err(User(failure))
				}
			}
		}

		## Close the connection, rolling back any open transaction.
		close! : Db => Try({}, [WrongContext])
		close! = |db| match SqliteHost.run!(db.handle.token(), [5]) {
			[0] | [48] => Ok({})
			[254] => Err(WrongContext)
			_ => crash "contract: malformed SQLite close answer"
		}

		encoder_for : encoding -> (Db, state -> Try(state, err))
			where [encoding.encode_handle : encoding, { attachment : HandleWire.Attachment, metadata : List(WireCodec.Field) }, state -> Try(state, err)]
		encoder_for = |encoding| {
			Encoding : encoding
			|database, encoder_state| Encoding.encode_handle(encoding, { attachment: HandleWire.attach(database.handle, []), metadata: [] }, encoder_state)
		}

		parser_for : encoding -> (state -> Try({ value : Db, rest : state }, err))
			where [encoding.parse_handle : encoding, { fields : List(WireCodec.FieldKind), state : state } -> Try({ value : { attachment : HandleWire.Attachment, metadata : List(WireCodec.Field) }, rest : state }, err), encoding.invalid_value : encoding, state -> err]
		parser_for = |encoding| {
			Encoding : encoding
			|parser_state| {
				{ value: { attachment, metadata: _ }, rest } = Encoding.parse_handle(encoding, { fields: [], state: parser_state })?
				{ handle, reach: _ } = HandleWire.take(attachment, 84) ? |_| Encoding.invalid_value(encoding, rest)
				Ok({ value: { handle }, rest })
			}
		}

		## Equal databases are the same host handle.
		is_eq : Db, Db -> Bool
		is_eq = |a, b| a.handle.is_eq(b.handle)

	}
}

open! : List(U8) => Try(Sqlite.Db, Sqlite.OpenError)
open! = |request| match SqliteHost.open!(request) {
	[0, .. as bytes] => {
		token = ServiceWire.get_u64(bytes, 0) ?? crash "contract: missing SQLite handle"
		Ok(Sqlite.Db.({ handle: EngineHost.handle_from_box(SqliteHost.boxed!(token)) }))
	}
	[216] => Err(InvalidName)
	[217] => Err(InvalidFile)
	[218] => Err(TooManyDatabases)
	[219, .. as reason] => Err(Unavailable(Str.from_utf8(reason) ?? crash "contract: invalid SQLite error"))
	[253] => Err(NotGranted)
	[254] => Err(WrongContext)
	_ => crash "contract: unknown SQLite open answer"
}

answer : List(U8) -> Try(List(U8), Sqlite.QueryError)
answer = |bytes| match bytes {
	[0, .. as result] => Ok(result)
	[48] => Err(Closed)
	[219, .. as reason] => Err(Sql(Str.from_utf8(reason) ?? crash "contract: invalid SQLite error"))
	[254] => Err(WrongContext)
	_ => crash "contract: unknown SQLite answer"
}

statement : List(U8), { sql : Str, params : List(Sqlite.Cell) } -> List(U8)
statement = |prefix, { sql, params }| params.fold(ServiceWire.put_str(prefix, sql), put_cell)

put_cell : List(U8), Sqlite.Cell -> List(U8)
put_cell = |bytes, cell| match cell {
	Null => bytes.append(0)
	Int(value) => ServiceWire.put_i64(bytes.append(1), value)
	Real(value) => ServiceWire.put_u64(bytes.append(2), value.to_bits())
	Text(value) => ServiceWire.put_str(bytes.append(3), value)
	Blob(value) => ServiceWire.put_u32(bytes.append(4), value.len().to_u32_wrap()).concat(value)
}

decode_rows : List(U8) -> Try(Sqlite.QueryResult, [Malformed])
decode_rows = |bytes| {
	completeness = match bytes.get(0) {
		Ok(0) => Complete
		Ok(1) => Truncated
		_ => return Err(Malformed)
	}
	width = ServiceWire.get_u32(bytes, 1) ? |_| Malformed
	var $at = 5.U64
	var $columns = []
	for _ in 0..<width {
		(name, after) = ServiceWire.get_str(bytes, $at) ? |_| Malformed
		$columns = $columns.append(name)
		$at = after
	}
	if width == 0 {
		return Err(Malformed)
	}
	var $rows = []
	while $at < bytes.len() {
		var $row = []
		for _ in 0..<width {
			{ cell, after } = read_cell(bytes, $at)?
			$row = $row.append(cell)
			$at = after
		}
		$rows = $rows.append($row)
	}
	Ok({ columns: $columns, rows: $rows, completeness })
}

read_cell : List(U8), U64 -> Try({ cell : Sqlite.Cell, after : U64 }, [Malformed])
read_cell = |bytes, at| {
	tag = bytes.get(at) ? |_| Malformed
	start = at + 1
	match tag {
		0 => Ok({ cell: Null, after: start })
		1 => Ok({ cell: Int(ServiceWire.get_i64(bytes, start) ? |_| Malformed), after: start + 8 })
		2 => Ok({ cell: Real(F64.from_bits(ServiceWire.get_u64(bytes, start) ? |_| Malformed)), after: start + 8 })
		3 => {
			(value, after) = ServiceWire.get_str(bytes, start) ? |_| Malformed
			Ok({ cell: Text(value), after })
		}
		4 => {
			len = (ServiceWire.get_u32(bytes, start) ? |_| Malformed).to_u64()
			after = start + 4 + len
			if after > bytes.len() {
				return Err(Malformed)
			}
			Ok({ cell: Blob(bytes.sublist({ start: start + 4, len })), after })
		}
		_ => Err(Malformed)
	}
}

## Typed parameters and result cells use the same encoding.
expect {
	row = [Null, Int(-2), Real(0.25), Text("Événement"), Blob([0, 255]), Blob([])]
	columns = ["a", "b", "c", "d", "e", "f"]
	head = columns.fold(ServiceWire.put_u32([1], 6), ServiceWire.put_str)
	decode_rows(row.fold(head, put_cell)) == Ok({ columns, rows: [row], completeness: Truncated })
}

## Missing columns, partial blobs and unknown tags fail the whole result.
expect {
	head = ServiceWire.put_str(ServiceWire.put_u32([0], 1), "x")
	decode_rows([0, 1]) == Err(Malformed) and decode_rows(head.concat([4, 2, 0, 0, 0, 1])) == Err(Malformed) and decode_rows(head.append(8)) == Err(Malformed)
}
