## Worker-only PCM output. Open answers a status byte followed on
## success by the token boxed once through boxed!.
AudioHost := [].{
	boxed! : U64 => Box(U64)
	open! : List(U8) => List(U8)
	write! : U64, List(F32) => U8
}
