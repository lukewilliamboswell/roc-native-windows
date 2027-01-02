import engine.Layout as Upstream

## Shared geometry types bridged from `roc-signals`.
##
## **When to use:** You inspect element measurements from `Signals.on_size` or
## `TeaUi.on_size`.
## **Where to start:** Read `width` and `height` from `Layout.Size`.
Layout := [].{

	## The observed content box in rounded pixels.
	Size : Upstream.Size
}
