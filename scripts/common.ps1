$ErrorActionPreference = 'Stop'

function Get-HermesPodman {
    $command = Get-Command podman.exe -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }
    $fallback = Join-Path $env:LOCALAPPDATA 'Programs\Podman\podman.exe'
    if (Test-Path -LiteralPath $fallback) { return $fallback }
    throw 'Установите Podman Desktop и Compose provider. См. README.md.'
}

function Invoke-HermesExternal {
    param([string]$Exe, [string[]]$Argv)
    $ErrorActionPreference = 'Continue'
    $output = @(& $Exe @Argv 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "$Exe failed: $($output -join "`n")" }
    return ($output -join "`n")
}

function Get-HermesSettings {
    param([string]$Directory)
    $settings = @{
        HERMES_INSTANCE=''; HERMES_MACHINE='hermes-wsl'
        HERMES_GATEWAY_PORT='8642'; HERMES_WEBUI_PORT='8787'
        HERMES_DASHBOARD_PORT='9119'; HERMES_SITE_PORT='8000'
    }
    $file = Join-Path $Directory '.env'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "Нет $file. Создайте экземпляр через create-instance.cmd." }
    foreach ($line in Get-Content -LiteralPath $file -Encoding UTF8) {
        if ($line -match '^\s*(HERMES_[A-Z_]+)\s*=\s*([^#]*?)\s*$' -and $settings.ContainsKey($Matches[1])) {
            $settings[$Matches[1]] = $Matches[2].Trim().Trim('"').Trim("'")
        }
    }
    foreach ($name in @('HERMES_INSTANCE','HERMES_MACHINE')) {
        if ($settings[$name] -notmatch '^[a-z0-9][a-z0-9_-]{0,62}$') { throw "Недопустимое имя в $name." }
    }
    $ports = @('HERMES_GATEWAY_PORT','HERMES_WEBUI_PORT','HERMES_DASHBOARD_PORT','HERMES_SITE_PORT')
    foreach ($name in $ports) {
        $number = 0
        if (-not [int]::TryParse($settings[$name],[ref]$number) -or $number -lt 1024 -or $number -gt 65535) { throw "Недопустимый порт в $name (1024–65535)." }
    }
    if (@($ports | ForEach-Object { [int]$settings[$_] } | Select-Object -Unique).Count -ne $ports.Count) { throw 'Порты сервисов одного экземпляра должны различаться.' }
    return $settings
}

function ConvertTo-HermesLinuxPath {
    param([string]$Path)
    $canonical = (Get-Item -LiteralPath $Path -ErrorAction Stop).FullName
    if ($canonical -notmatch '^([A-Za-z]):\\') { throw 'Проект должен находиться на локальном диске Windows, не в UNC-папке.' }
    return '/mnt/' + $Matches[1].ToLowerInvariant() + $canonical.Substring(2).Replace('\','/')
}

function ConvertTo-HermesShellLiteral {
    param([string]$Value)
    # POSIX shell quoting: an apostrophe is closed, escaped, and reopened.
    return "'" + $Value.Replace("'", "'\''") + "'"
}

function Assert-HermesChildPath {
    param([string]$Parent,[string]$Child)
    $root = [IO.Path]::GetFullPath($Parent).TrimEnd('\') + '\'
    $full = [IO.Path]::GetFullPath($Child)
    if (-not $full.StartsWith($root,[StringComparison]::OrdinalIgnoreCase)) { throw "Путь выходит за пределы $Parent" }
    return $full
}

function Write-HermesInstanceLaunchers {
    param([string]$Directory)
    foreach ($entry in @{'start.cmd'='Start';'stop.cmd'='Stop';'terminal.cmd'='Terminal';'status.cmd'='Status';'enable-lan.cmd'='Network';'build-image.cmd'='Build'}.GetEnumerator()) {
        $content = @"
@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\..\scripts\manage-hermes.ps1" -Action $($entry.Value) -InstanceDir "%~dp0."
set "hermes_exit=%errorlevel%"
if not "$($entry.Value)"=="Terminal" pause
if "$($entry.Value)"=="Terminal" if not "%hermes_exit%"=="0" pause
exit /b %hermes_exit%
"@
        [IO.File]::WriteAllText((Join-Path $Directory $entry.Key),($content.TrimEnd()+"`r`n").Replace("`r`n","`n").Replace("`n","`r`n"),[Text.Encoding]::ASCII)
    }
}
