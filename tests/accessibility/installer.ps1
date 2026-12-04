param(
    [Parameter(Mandatory)] [string] $PackageDirectory,
    [Parameter(Mandatory)] [ValidateSet('x64mingw', 'arm64mingw')] [string] $Target
)

$ErrorActionPreference = 'Stop'
$installerTimeoutMs = 300000
$packages = (Resolve-Path -LiteralPath $PackageDirectory).Path
$scratch = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) "roc-windows-msi-$([Guid]::NewGuid())")
$installDirectory = Join-Path $scratch.FullName 'installed'
$installedExe = Join-Path $installDirectory 'reading-list.exe'
$productCodes = [Collections.Generic.List[string]]::new()
$observeSettings = @{}
foreach ($name in @('ROC_HOST_OBSERVE', 'ROC_HOST_OBSERVE_DETAIL')) {
    $observeSettings[$name] = [Environment]::GetEnvironmentVariable($name)
    [Environment]::SetEnvironmentVariable($name, $null)
}

# Call msi.dll directly rather than WindowsInstaller.Installer COM, whose
# IDispatch marshaling fails with DISP_E_TYPEMISMATCH on PowerShell 7 runners.
if (-not ('RocWindowsMsiReader' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class RocWindowsMsiReader {
    [DllImport("msi.dll", CharSet = CharSet.Unicode)]
    static extern uint MsiOpenDatabaseW(string szDatabasePath, IntPtr szPersist, out uint phDatabase);

    [DllImport("msi.dll", CharSet = CharSet.Unicode)]
    static extern uint MsiDatabaseOpenViewW(uint hDatabase, string szQuery, out uint phView);

    [DllImport("msi.dll")]
    static extern uint MsiViewExecute(uint hView, uint hRecord);

    [DllImport("msi.dll")]
    static extern uint MsiViewFetch(uint hView, out uint phRecord);

    [DllImport("msi.dll", CharSet = CharSet.Unicode)]
    static extern uint MsiRecordGetStringW(uint hRecord, uint iField, StringBuilder szValueBuf, ref uint pcchValueBuf);

    [DllImport("msi.dll")]
    static extern uint MsiCloseHandle(uint hAny);

    public static string GetProductCode(string msiPath) {
        uint db = 0, view = 0, rec = 0;
        try {
            uint rc = MsiOpenDatabaseW(msiPath, IntPtr.Zero, out db);
            if (rc != 0) throw new InvalidOperationException("MsiOpenDatabaseW failed with error " + rc + " for " + msiPath);
            rc = MsiDatabaseOpenViewW(db, "SELECT `Value` FROM `Property` WHERE `Property` = 'ProductCode'", out view);
            if (rc != 0) throw new InvalidOperationException("MsiDatabaseOpenViewW failed with error " + rc);
            rc = MsiViewExecute(view, 0);
            if (rc != 0) throw new InvalidOperationException("MsiViewExecute failed with error " + rc);
            rc = MsiViewFetch(view, out rec);
            if (rc == 259) throw new InvalidOperationException(msiPath + " has no ProductCode.");
            if (rc != 0) throw new InvalidOperationException("MsiViewFetch failed with error " + rc);
            uint len = 256;
            var sb = new StringBuilder((int)len);
            rc = MsiRecordGetStringW(rec, 1, sb, ref len);
            if (rc == 234) {
                len += 1;
                sb = new StringBuilder((int)len);
                rc = MsiRecordGetStringW(rec, 1, sb, ref len);
            }
            if (rc != 0) throw new InvalidOperationException("MsiRecordGetStringW failed with error " + rc);
            return sb.ToString();
        } finally {
            if (rec != 0) MsiCloseHandle(rec);
            if (view != 0) MsiCloseHandle(view);
            if (db != 0) MsiCloseHandle(db);
        }
    }
}
'@
}

function Get-ProductCode($msi) {
    [RocWindowsMsiReader]::GetProductCode($msi)
}

# Runs msiexec with a deadline. 1605 means the product is not installed, which
# an uninstall reports when an upgrade already removed it.
function Invoke-Installer($operation, $package, $log, $destination, [int[]] $accepted = @(0)) {
    $arguments = @($operation, ('"{0}"' -f $package), '/qn', '/norestart', '/l*v', ('"{0}"' -f $log))
    if ($destination) { $arguments += ('INSTALLDIR="{0}"' -f $destination) }
    $process = Start-Process msiexec.exe -ArgumentList $arguments -WindowStyle Hidden -PassThru
    # Caching the handle keeps ExitCode readable after the process exits.
    [void] $process.Handle
    if (!$process.WaitForExit($installerTimeoutMs)) {
        $process.Kill()
        [void] $process.WaitForExit(5000)
        throw "Windows Installer $operation $package exceeded $($installerTimeoutMs / 1000) seconds."
    }
    if ($process.ExitCode -notin $accepted) {
        if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log -Tail 100 | Write-Host }
        throw "Windows Installer $operation exited with code $($process.ExitCode)."
    }
}

$passed = $false
try {
    foreach ($version in @('1.0.0', '1.0.1')) {
        $msi = Join-Path $packages "reading-list-$Target-$version.msi"
        $digestFile = Join-Path $packages "reading-list-$Target-$version.exe.sha256"
        $expected = (Get-Content -LiteralPath $digestFile -Raw).Trim()
        $code = Get-ProductCode $msi
        if (!$productCodes.Contains($code)) { $productCodes.Add($code) }
        Invoke-Installer '/i' $msi (Join-Path $scratch.FullName "install-$version.log") $installDirectory
        if ((Get-FileHash -LiteralPath $installedExe).Hash -ne $expected) {
            throw "Installed Reading List $version differs from the built executable."
        }
        $app = Start-Process -FilePath $installedExe -WorkingDirectory $installDirectory -PassThru
        try {
            if (!$app.WaitForInputIdle(10000) -or $app.HasExited) { throw "Installed Reading List $version failed to start." }
        } finally {
            if (!$app.HasExited -and (!$app.CloseMainWindow() -or !$app.WaitForExit(2000))) {
                $app.Kill()
                [void] $app.WaitForExit(2000)
            }
        }
    }
    $passed = $true
} finally {
    $uninstallErrors = @()
    # Uninstall every product this run may have installed, newest first, even
    # when an install failed or timed out part way.
    for ($index = $productCodes.Count - 1; $index -ge 0; --$index) {
        try {
            Invoke-Installer '/x' $productCodes[$index] (Join-Path $scratch.FullName "uninstall-$index.log") $null @(0, 1605)
        } catch {
            $uninstallErrors += $_
        }
    }
    $leftover = Test-Path -LiteralPath $installedExe
    foreach ($name in $observeSettings.Keys) {
        [Environment]::SetEnvironmentVariable($name, $observeSettings[$name])
    }
    if ($uninstallErrors -or $leftover) {
        Write-Warning "Keeping installer logs in $($scratch.FullName)."
    } else {
        Remove-Item -LiteralPath $scratch.FullName -Recurse -Force -ErrorAction SilentlyContinue
    }
    if ($passed) {
        if ($uninstallErrors) { throw $uninstallErrors[0] }
        if ($leftover) { throw 'Uninstall left the Reading List executable in place.' }
    }
}
Write-Output "PASS Reading List MSI install, upgrade, launch, and uninstall ($Target)."
