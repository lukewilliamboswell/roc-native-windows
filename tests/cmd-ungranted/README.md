# Cmd without the grant

This app calls `Win.Cmd` from a worker task but does not register
`Win.Features.cmd`. Its spec scripts the program with a process fixture
and checks that the launch still answers `NotPermitted`: a fixture cannot
grant anything.

From the repository root, prepare the host with `blueprint run bundle`.
Then run the spec from this directory on a Windows desktop.

```sh
cd tests/cmd-ungranted
roc ../../cli/windows.roc -- test
```
