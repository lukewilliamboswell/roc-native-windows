## Only the Serial and Hid modules construct these byte requests.
DeviceHost := [].{
	serial! : U64, List(U8) => List(U8)
	hid! : U64, List(U8) => List(U8)
	boxed! : U64 => Box(U64)
}
