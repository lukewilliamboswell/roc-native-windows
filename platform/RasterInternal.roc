import FileInternal

## Internal opaque raster representation shared by UI controls and `Clipboard`.
RasterInternal := [].{

	## Underlying raster backing: either validated straight RGBA pixels or a
	## host-decoded image handle.
	Data : [Raw({ width : U32, height : U32, rgba : List(U8) }), Decoded(FileInternal.File)]

	## Immutable image data in sRGB with straight (unpremultiplied) RGBA input
	## or a host-decoded raster handle.
	Raster :: { data : Data }.{

		## Rasters are equal when they wrap identical pixel payloads or host handles.
		is_eq : Raster, Raster -> Bool
		is_eq = |left, right| left.data == right.data
	}

	## Wrap validated straight RGBA pixels into a `Raster`.
	from_raw : { width : U32, height : U32, rgba : List(U8) } -> Raster
	from_raw = |raw| Raster.{ data: Raw(raw) }

	## Wrap a host-decoded image handle into a `Raster`.
	from_decoded : FileInternal.File -> Raster
	from_decoded = |file| Raster.{ data: Decoded(file) }

	## Inspect the internal backing of a `Raster` for host wire binding.
	data : Raster -> Data
	data = |Raster.{ data: value }| value
}
