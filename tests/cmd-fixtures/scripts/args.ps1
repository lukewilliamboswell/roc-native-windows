# The PowerShell fixture for Cmd. Run as
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File args.ps1 ARGS...
# it writes each argument on a line of its own, as `arg: VALUE`, then
# `done` to stderr. `-ExecutionPolicy Bypass` sets the policy for that one
# process; no machine setting changes.
param([Parameter(ValueFromRemainingArguments = $true)] [string[]] $Rest)
foreach ($value in $Rest) {
    Write-Output "arg: $value"
}
[Console]::Error.WriteLine('done')
