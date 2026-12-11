import engine.Layout as SharedLayout

## The Windows platform's Layout API forwards to the shared engine package.
Layout := [].{

	## Rounded offsets from the scroller's start edges, clamped at zero.
	Scroll : SharedLayout.Scroll

	## The observed content box in rounded device-independent pixels (DIPs).
	Size : SharedLayout.Size

	## Intersection with the viewport (or the ahead observation's margins).
	## The ratio is in thousandths, from zero through one thousand.
	Seen : SharedLayout.Seen

}
