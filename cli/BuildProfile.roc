## How Roc compiles an application.
BuildProfile := [].{
	Profile : [Dev, Size, Speed]

	## The profile's command-line name.
	name : Profile -> Str
	name = |profile|
		match profile {
			Dev => "dev"
			Size => "size"
			Speed => "speed"
		}

	# TODO(slow-lambda-sets)
	# TODO(specialized-crashes)
	# TODO(specialized-wrong-write)
	## The specialization setting of every optimized build.
	specialization : List(Str)
	specialization = ["--specialize=no"]

	## The compiler flags for one profile.
	flags : Profile -> List(Str)
	flags = |profile|
		match profile {
			Dev => ["--opt=dev"]
			Size => ["--opt=size"]
			Speed => ["--opt=speed"].concat(BuildProfile.specialization)
		}
}

## Each profile selects its compiler settings explicitly.
expect [Dev, Size, Speed].map(BuildProfile.flags) == [["--opt=dev"], ["--opt=size"], ["--opt=speed", "--specialize=no"]]
