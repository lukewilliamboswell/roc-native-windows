## Staged for pure tests only. Any attempted native effect is a test failure.
GrantHost := [].{
	Grant :: { register! : () => U8 }

	Config :: { grants : List(Grant) }

	grant : (() => U8) -> Grant
	grant = |register!| { register!: register! }

	config : List(Grant) -> Config
	config = |grants| { grants: grants }

	run_all! : Config => List(U8)
	run_all! = |configured| {
		var $codes = []
		for entry in configured.grants {
			$codes = $codes.append((entry.register!)())
		}
		$codes
	}

	audio! : () => U8
	audio! = || crash "roc-star: Windows effects unavailable"

	clipboard! : () => U8
	clipboard! = || crash "roc-star: Windows effects unavailable"

	clipboard_read! : () => U8
	clipboard_read! = || crash "roc-star: Windows effects unavailable"

	cmd! : () => U8
	cmd! = || crash "roc-star: Windows effects unavailable"

	direct3d! : () => U8
	direct3d! = || crash "roc-star: Windows effects unavailable"

	files! : () => U8
	files! = || crash "roc-star: Windows effects unavailable"

	hid! : List(U8) => U8
	hid! = |_| crash "roc-star: Windows effects unavailable"

	serial! : List(U8) => U8
	serial! = |_| crash "roc-star: Windows effects unavailable"

	http! : List(U8) => U8
	http! = |_| crash "roc-star: Windows effects unavailable"

	image_codecs! : () => U8
	image_codecs! = || crash "roc-star: Windows effects unavailable"

	notifications! : List(U8) => U8
	notifications! = |_| crash "roc-star: Windows effects unavailable"

	print! : () => U8
	print! = || crash "roc-star: Windows effects unavailable"

	pty! : () => U8
	pty! = || crash "roc-star: Windows effects unavailable"

	single_instance! : List(U8) => U8
	single_instance! = |_| crash "roc-star: Windows effects unavailable"

	sqlite! : () => U8
	sqlite! = || crash "roc-star: Windows effects unavailable"

	taskbar! : () => U8
	taskbar! = || crash "roc-star: Windows effects unavailable"

	tcp! : List(U8) => U8
	tcp! = |_| crash "roc-star: Windows effects unavailable"

	telemetry! : () => U8
	telemetry! = || crash "roc-star: Windows effects unavailable"

	tray! : () => U8
	tray! = || crash "roc-star: Windows effects unavailable"

	video! : () => U8
	video! = || crash "roc-star: Windows effects unavailable"

	workers! : () => U8
	workers! = || crash "roc-star: Windows effects unavailable"
}
