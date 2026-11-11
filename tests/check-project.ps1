# Быстрая проверка структуры, PowerShell и защиты локальных данных; без запуска VM.
$ErrorActionPreference='Stop'
$root=(Get-Item -LiteralPath (Join-Path $PSScriptRoot '..')).FullName
. (Join-Path $root 'scripts\common.ps1')
foreach ($file in Get-ChildItem -LiteralPath (Join-Path $root 'scripts') -Filter '*.ps1') {
    $tokens=$null; $errors=$null
    [void][Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$tokens,[ref]$errors)
    if ($errors.Count) { throw ($errors | Out-String) }
}
$temp=Join-Path ([IO.Path]::GetTempPath()) ('hermes-project-check-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp | Out-Null
try {
    [IO.File]::WriteAllText((Join-Path $temp '.env'),"HERMES_INSTANCE=hermes-test`nHERMES_SITE_PORT=8000`n")
    $settings=Get-HermesSettings $temp
    if ($settings.HERMES_SITE_PORT -ne '8000') { throw 'Port parsing failed' }
    [IO.File]::AppendAllText((Join-Path $temp '.env'),"HERMES_WEBUI_PORT=8000`n")
    $rejected=$false
    try { $null=Get-HermesSettings $temp } catch { $rejected=$true }
    if (-not $rejected) { throw 'Duplicate ports accepted' }
    $rejected=$false
    try { $null=Assert-HermesChildPath $temp (Join-Path $temp '..\escape') } catch { $rejected=$true }
    if (-not $rejected) { throw 'Escaping path accepted' }
    Write-HermesInstanceLaunchers $temp
    if (@(Get-ChildItem -LiteralPath $temp -Filter '*.cmd').Count -ne 6) { throw 'Missing launcher' }
    if ((ConvertTo-HermesShellLiteral "a'b") -ne "'a'\''b'") { throw 'Shell quoting failed' }
} finally {
    $full=[IO.Path]::GetFullPath($temp)
    $allowed=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')+'\'
    if (-not $full.StartsWith($allowed,[StringComparison]::OrdinalIgnoreCase) -or (Split-Path $full -Leaf) -notlike 'hermes-project-check-*') { throw 'Unexpected cleanup target' }
    Remove-Item -LiteralPath $full -Recurse -Force
}
Write-Host 'OK: PowerShell, parsing, unique ports, path boundaries, shell quoting, launchers.'
