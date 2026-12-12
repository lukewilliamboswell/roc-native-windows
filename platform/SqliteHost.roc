## SQLite worker calls. Requests and answers use little-endian numbers
## and length-prefixed UTF-8 strings. Each answer starts with a status byte.
SqliteHost := [].{
	open! : List(U8) => List(U8)
	boxed! : U64 => Box(U64)
	run! : U64, List(U8) => List(U8)
}
