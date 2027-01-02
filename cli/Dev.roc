## The development rebuild protocol between the app and its launcher.
Dev := [].{
	DevHome : [Bare, Bundled]
	DevOutcome : [InitialBuild, Exited(I32), Signaled(I32), Built, BuildFailed]
	DevBinary : [NoPriorBuild, HasPriorBuild]
	DevAction : [BuildAndRun, BuildAndRelaunch, RelaunchPrior, StopWith(I32)]

	reload_status : I32
	reload_status = 82

	step : { outcome : DevOutcome, prior : DevBinary } -> DevAction
	step = |{ outcome, prior }|
		match outcome {
			InitialBuild | Built => BuildAndRun
			Exited(code) if code == Dev.reload_status => BuildAndRelaunch
			Exited(code) => StopWith(code)
			Signaled(signal) => StopWith(128 + signal)
			BuildFailed if prior == HasPriorBuild => RelaunchPrior
			BuildFailed => StopWith(1)
		}
}

expect {
	Dev.step({ outcome: InitialBuild, prior: NoPriorBuild }) == BuildAndRun
		and Dev.step({ outcome: BuildFailed, prior: NoPriorBuild }) == StopWith(1)
		and Dev.step({ outcome: BuildFailed, prior: HasPriorBuild }) == RelaunchPrior
		and Dev.step({ outcome: Built, prior: HasPriorBuild }) == BuildAndRun
		and Dev.step({ outcome: Exited(82), prior: HasPriorBuild }) == BuildAndRelaunch
		and Dev.step({ outcome: Exited(0), prior: HasPriorBuild }) == StopWith(0)
		and Dev.step({ outcome: Exited(17), prior: HasPriorBuild }) == StopWith(17)
		and Dev.step({ outcome: Signaled(15), prior: HasPriorBuild }) == StopWith(143)
}
