# Generated from examples/media-player/scaffold.txt and examples/counter/scaffold.txt.
import Scaffold
import "../examples/media-player/LICENSE" as starter_license : Str
import "../examples/media-player/README.md" as starter_readme_md : Str
import "../examples/media-player/THIRD_PARTY_LICENSES.md" as starter_third_party_licenses_md : Str
import "../examples/media-player/assets.json" as starter_assets_json : Str
import "../examples/media-player/assets/aurora.ico" as starter_assets_aurora_ico : List(U8)
import "../examples/media-player/assets/clips/signal.mp4" as starter_assets_clips_signal_mp4 : List(U8)
import "../examples/media-player/assets/clips/sync-test.mp4" as starter_assets_clips_sync_test_mp4 : List(U8)
import "../examples/media-player/assets/shaders/aurora.cso" as starter_assets_shaders_aurora_cso : List(U8)
import "../examples/media-player/assets/tracks/afterglow.mp3" as starter_assets_tracks_afterglow_mp3 : List(U8)
import "../examples/media-player/assets/tracks/glass.mp3" as starter_assets_tracks_glass_mp3 : List(U8)
import "../examples/media-player/assets/tracks/polymorphic-defunctionalization.mp3" as starter_assets_tracks_polymorphic_defunctionalization_mp3 : List(U8)
import "../examples/media-player/assets/tracks/tidal.wav" as starter_assets_tracks_tidal_wav : List(U8)
import "../examples/media-player/logic/Player.roc" as starter_logic_player_roc : Str
import "../examples/media-player/logic/Transport.roc" as starter_logic_transport_roc : Str
import "../examples/media-player/logic/main.roc" as starter_logic_main_roc : Str
import "../examples/media-player/shaders/aurora.hlsl" as starter_shaders_aurora_hlsl : Str
import "../examples/media-player/src/Peaks.roc" as starter_src_peaks_roc : Str
import "../examples/media-player/src/main.roc" as starter_src_main_roc : Str
import "../examples/media-player/tests/specs/folder.scm" as starter_tests_specs_folder_scm : Str
import "../examples/media-player/tests/specs/playback.scm" as starter_tests_specs_playback_scm : Str
import "../examples/media-player/tests/specs/player.scm" as starter_tests_specs_player_scm : Str
import "../examples/media-player/tests/specs/sync-test.scm" as starter_tests_specs_sync_test_scm : Str
import "../examples/media-player/tests/star/correctness.roc" as starter_tests_star_correctness_roc : Str
import "../examples/media-player/tools/sync_test.py" as starter_tools_sync_test_py : Str
import "../examples/media-player/windows.json" as starter_windows_json : Str
import "../examples/counter/LICENSE" as simple_license : Str
import "../examples/counter/README.md" as simple_readme_md : Str
import "../examples/counter/assets.json" as simple_assets_json : Str
import "../examples/counter/assets/counter.ico" as simple_assets_counter_ico : List(U8)
import "../examples/counter/assets/counter.png" as simple_assets_counter_png : List(U8)
import "../examples/counter/src/main.roc" as simple_src_main_roc : Str
import "../examples/counter/tests/specs/counter.scm" as simple_tests_specs_counter_scm : Str
import "../examples/counter/tests/specs/demo.scm" as simple_tests_specs_demo_scm : Str
import "../examples/counter/windows.json" as simple_windows_json : Str

## What this copy of the tool ships with: the release it belongs to, that
## release's platform, the Roc it was tested with, and the templates `init` writes.
Bundle := [].{

	## A file `init` writes, by its path in the app: text, or bytes such
	## as an image.
	File : { path : Str, contents : [Text(Str), Bytes(List(U8))] }

	## The roc-native-windows release this copy of the tool belongs to.
	version : Str
	version = "development"

	## The release's platform bundle, which `init` names in the app's
	## `src/main.roc`.
	platform_url : Str
	platform_url = "platform/main.roc"

	## The versioned filename prefix of the tool bundle.
	tool_prefix : Str
	tool_prefix = "windows-development-"

	## The Roc the release was built and tested with.
	roc_version : Str
	roc_version = "development"

	## The files `init` writes: the media-player example (`examples/media-player`),
	## with its logic package, assets and tests.
	starter : List(File)
	starter = [
		{ path: "LICENSE", contents: Text(starter_license) },
		{ path: "README.md", contents: Text(starter_readme_md) },
		{ path: "THIRD_PARTY_LICENSES.md", contents: Text(starter_third_party_licenses_md) },
		{ path: "assets.json", contents: Text(starter_assets_json) },
		{ path: "assets/aurora.ico", contents: Bytes(starter_assets_aurora_ico) },
		{ path: "assets/clips/signal.mp4", contents: Bytes(starter_assets_clips_signal_mp4) },
		{ path: "assets/clips/sync-test.mp4", contents: Bytes(starter_assets_clips_sync_test_mp4) },
		{ path: "assets/shaders/aurora.cso", contents: Bytes(starter_assets_shaders_aurora_cso) },
		{ path: "assets/tracks/afterglow.mp3", contents: Bytes(starter_assets_tracks_afterglow_mp3) },
		{ path: "assets/tracks/glass.mp3", contents: Bytes(starter_assets_tracks_glass_mp3) },
		{ path: "assets/tracks/polymorphic-defunctionalization.mp3", contents: Bytes(starter_assets_tracks_polymorphic_defunctionalization_mp3) },
		{ path: "assets/tracks/tidal.wav", contents: Bytes(starter_assets_tracks_tidal_wav) },
		{ path: "logic/Player.roc", contents: Text(Scaffold.source(starter_logic_player_roc, "#")) },
		{ path: "logic/Transport.roc", contents: Text(Scaffold.source(starter_logic_transport_roc, "#")) },
		{ path: "logic/main.roc", contents: Text(Scaffold.source(starter_logic_main_roc, "#")) },
		{ path: "shaders/aurora.hlsl", contents: Text(starter_shaders_aurora_hlsl) },
		{ path: "src/Peaks.roc", contents: Text(Scaffold.source(starter_src_peaks_roc, "#")) },
		{ path: "src/main.roc", contents: Text(Scaffold.source(starter_src_main_roc, "#")) },
		{ path: "tests/specs/folder.scm", contents: Text(Scaffold.source(starter_tests_specs_folder_scm, ";")) },
		{ path: "tests/specs/playback.scm", contents: Text(Scaffold.source(starter_tests_specs_playback_scm, ";")) },
		{ path: "tests/specs/player.scm", contents: Text(Scaffold.source(starter_tests_specs_player_scm, ";")) },
		{ path: "tests/specs/sync-test.scm", contents: Text(Scaffold.source(starter_tests_specs_sync_test_scm, ";")) },
		{ path: "tests/star/correctness.roc", contents: Text(Scaffold.source(starter_tests_star_correctness_roc, "#")) },
		{ path: "tools/sync_test.py", contents: Text(starter_tools_sync_test_py) },
		{ path: "windows.json", contents: Text(starter_windows_json) },
	]

	## The files `init --simple` writes: the counter example (`examples/counter`),
	## with its specs.
	simple : List(File)
	simple = [
		{ path: "LICENSE", contents: Text(simple_license) },
		{ path: "README.md", contents: Text(simple_readme_md) },
		{ path: "assets.json", contents: Text(simple_assets_json) },
		{ path: "assets/counter.ico", contents: Bytes(simple_assets_counter_ico) },
		{ path: "assets/counter.png", contents: Bytes(simple_assets_counter_png) },
		{ path: "src/main.roc", contents: Text(Scaffold.source(simple_src_main_roc, "#")) },
		{ path: "tests/specs/counter.scm", contents: Text(Scaffold.source(simple_tests_specs_counter_scm, ";")) },
		{ path: "tests/specs/demo.scm", contents: Text(Scaffold.source(simple_tests_specs_demo_scm, ";")) },
		{ path: "windows.json", contents: Text(simple_windows_json) },
	]
}
