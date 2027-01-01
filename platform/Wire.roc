import engine.Wire as SharedWire
import engine.WireCodec
import FileWire

## Encode and decode typed values that cross between an app and its workers,
## and between TEA parents and Signals islands.
##
## **When to use:** You pass structured values across `Worker` requests or
## `Tea.island` boundaries via `Wire.Sendable`.
## **Where to start:** Derive `encoder_for : _` and `parser_for : _` on your
## nominal types, or use `Wire.Bytes` for bulk byte buffers.
Wire := [].{

	## Types that can cross between instances, with derived or handwritten
	## codecs. Functions and absent codecs are compile errors.
	a.Sendable :
		where [
			a.encoder_for : WireCodec.Format -> (a, Enc(Scope) -> Try(Enc(Scope), [])),
			a.parser_for : WireCodec.Format -> (State(Scope) -> Try({ value : a, rest : State(Scope) }, Error)),
		]

	## The opaque item writer a handwritten encoder receives and returns.
	Enc(scope) : WireCodec.Enc(scope)

	## The opaque cursor a handwritten decoder receives and advances.
	State(scope) : WireCodec.State(scope)

	## An open container. Its callback receives the writer for each item.
	Items(scope) : WireCodec.Items(scope)

	## The accumulator a handwritten record encoder threads through fields.
	Fields(scope) : WireCodec.Fields(scope)

	## The accumulator a handwritten dictionary encoder threads through entries.
	Entries(scope) : WireCodec.Entries(scope)

	## A wrong wire value at a byte offset or a missing required field.
	Error : WireCodec.Error

	## The opaque context a codec carries alongside an attached handle.
	Scope : FileWire.Scope

	## An attached resource already supplied by the format. Pass it through
	## the codec's hooks to retain its existing authority.
	Attachment(scope) : WireCodec.Attachment(scope)

	## One metadata field in an attachment's codec.
	Field : WireCodec.Field

	## Select the field shapes a handwritten attachment reader expects.
	FieldKind : WireCodec.FieldKind

	## A bulk byte string, written and read as one block. Decoding may share
	## the input buffer. An empty Bytes is a CBOR byte string; an ordinary
	## empty derived list is an array, so the two types are distinct at empty.
	Bytes : SharedWire.Bytes
}
