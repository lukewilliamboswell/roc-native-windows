# Contributing

To try a change on Windows, [install the build tools](docs/contributing.adoc#verify-native-windows)
and run these commands from the repository root.

```powershell
blueprint run example -- fluent
blueprint run check
```

The first command builds the host and launches the Fluent example.
The second runs the source checks for a pull request. To exercise Win32
behaviour, [build the platform and run the native scenarios](docs/contributing.adoc#verify-native-windows).

[Platform architecture](docs/architecture.adoc#engine-and-host) explains how
Roc and Win32 share the work. See the contributor guide for
[scene tests](docs/contributing.adoc#property-tests),
[work budgets](docs/contributing.adoc#work-budgets) and
[release staging](docs/contributing.adoc#stage-a-release).
