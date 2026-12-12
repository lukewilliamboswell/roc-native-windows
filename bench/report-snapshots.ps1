# Run from the repository root after building bench/report-snapshots.roc.
$ErrorActionPreference = 'Stop'
$binary = (Resolve-Path -LiteralPath build/report-snapshots.exe).Path
foreach ($trial in 1..5) {
    foreach ($shape in 'tall', 'wide') {
        $start = [System.Diagnostics.ProcessStartInfo]::new($binary, $shape)
        $start.CreateNoWindow = $true
        $start.UseShellExecute = $false
        $start.RedirectStandardInput = $true
        $start.RedirectStandardOutput = $true
        $process = [System.Diagnostics.Process]::Start($start)
        try {
            foreach ($phase in 'startup', 'input', 'frozen', 'iterated', 'collected') {
                $line = $process.StandardOutput.ReadLine()
                if ($line -ne $phase) { throw "Expected $phase. Got '$line'." }
                $process.Refresh()
                [pscustomobject]@{
                    Trial = $trial
                    Shape = $shape
                    Phase = $phase
                    PeakBytes = $process.PeakWorkingSet64
                    ResidentBytes = $process.WorkingSet64
                    PrivateBytes = $process.PrivateMemorySize64
                }
                $process.StandardInput.WriteLine("next")
            }
            $process.WaitForExit()
            if ($process.ExitCode -ne 0) { throw "Probe failed with $($process.ExitCode)." }
        } finally {
            $process.StandardInput.Close()
            $process.Dispose()
        }
    }
}
