## The worker calls behind Pty. Launch requests use Cmd's byte encoding.
PtyHost := [].{
	kill! : U64 => List(U8)
	mint! : () => Box(U64)
	read! : U64 => List(U8)
	resize! : U64, U16, U16 => List(U8)
	spawn! : U64, List(U8), U16, U16 => List(U8)
	wait! : U64 => List(U8)
	write! : U64, List(U8) => List(U8)
	writer! : U64, U64 => List(U8)
}
