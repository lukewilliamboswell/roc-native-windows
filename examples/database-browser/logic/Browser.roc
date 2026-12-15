## Pure SQL editor, display and navigation rules.
Browser := [].{
	Cell : [Null, Int(I64), Real(F64), Text(Str), Blob(List(U8))]
	Draft : { sql : Str, parameter : Str }
	SchemaObject : { kind : Str, name : Str, table : Str, column : Str, declared : Str }

	## Bind ?1 as a number, NULL or text. A leading colon forces text,
	## including the empty string. An empty field leaves the statement unbound.
	parameters : Str -> List(Cell)
	parameters = |input| {
		if input.is_empty() {
			return []
		}
		if input.starts_with(":") {
			return [Text(Str.from_utf8(input.to_utf8().drop_first(1)) ?? "")]
		}
		if input == "NULL" {
			return [Null]
		}
		match I64.from_str(input) {
			Ok(number) => [Int(number)]
			Err(_) => match F64.from_str(input) {
				Ok(number) => [Real(number)]
				Err(_) => [Text(input)]
			}
		}
	}

	## A table name comes from the selected database. Double embedded
	## quotation marks to keep the name inside one SQLite identifier.
	select_table : Str -> Draft
	select_table = |name| {
		sql: "SELECT * FROM \"${name.replace_each("\"", "\"\"")}\"",
		parameter: "",
	}

	## Format cells for the grid and CSV. Hex preserves byte order.
	display : Cell -> Str
	display = |cell| match cell {
		Null => "NULL"
		Int(value) => value.to_str()
		Real(value) => value.to_str()
		Text(text) => text
		Blob(bytes) => {
			digits = "0123456789ABCDEF".to_utf8()
			var $out = [88.U8, 39]
			for byte in bytes {
				$out = $out.append(digits.get(byte.to_u64() // 16) ?? 48).append(digits.get(byte.to_u64() % 16) ?? 48)
			}
			Str.from_utf8($out.append(39)) ?? crash "hex digits are ASCII"
		}
	}

	## Keep the metadata from the schema query in display order.
	schema : List(List(Cell)) -> List(SchemaObject)
	schema = |rows| rows.keep_oks(
		|row| match row {
			[Text(kind), Text(name), Text(table), Text(column), Text(declared)] => Ok({ kind, name, table, column, declared })
			_ => Err(InvalidSchemaRow)
		},
	)
}

## Force numeric-looking text and preserve typed numbers.
expect {
	Browser.parameters(":001") == [Text("001")]
		and Browser.parameters("NULL") == [Null]
		and Browser.parameters(":") == [Text("")]
		and Browser.parameters("") == []
		and Browser.parameters("-13") == [Int(-13)]
		and Browser.parameters("4.25") == [Real(4.25)]
		and Browser.parameters("1.2.3") == [Text("1.2.3")]
}

## Hostile names stay inside one quoted identifier.
expect Browser.select_table("t\"; SELECT 1; --").sql == "SELECT * FROM \"t\"\"; SELECT 1; --\""

## Empty blobs differ from NULL.
expect Browser.display(Blob([])) == "X''" and Browser.display(Blob([0, 192, 241, 255])) == "X'00C0F1FF'" and Browser.display(Null) == "NULL"
