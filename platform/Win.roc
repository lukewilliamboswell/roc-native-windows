import Clipboard
import Cmd
import Features
import Files
import System
import Tcp
import Ui

## Windows controls, effects, and packaged resources.
Win := [].{
	Clipboard : Clipboard
	Cmd : Cmd
	Features : Features
	Files : Files
	System : System
	Tcp : Tcp
	Ui : Ui

	## Reference an asset declared in the app's assets.json catalog.
	asset : Str -> Str
	asset = |name| "asset-ref:${name}"
}
