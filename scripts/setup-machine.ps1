param(
    [ValidatePattern('^[a-z0-9][a-z0-9_-]{0,62}$')][string]$Machine='hermes-wsl',
    [switch]$Worker
)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
$project=(Get-Item -LiteralPath (Join-Path $PSScriptRoot '..')).FullName
if (-not $Worker) {
    $local=Join-Path $project '.local'
    New-Item -ItemType Directory -Path $local -Force | Out-Null
    $log=Join-Path $local ('setup-'+[guid]::NewGuid().ToString('N')+'.log')
    $child=Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Machine $Machine -Worker" -WindowStyle Hidden -PassThru -RedirectStandardOutput $log -RedirectStandardError "$log.err"
    Write-Host 'Подготавливаю общую WSL-машину. Первая загрузка может занять несколько минут...'
    $null = $child.Handle; $child.WaitForExit(); $child.Refresh()
    Get-Content -LiteralPath $log -Encoding UTF8
    if ($child.ExitCode -ne 0) { Get-Content -LiteralPath "$log.err" -Encoding UTF8 }
    exit $child.ExitCode
}
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$env:CONTAINERS_MACHINE_PROVIDER='wsl'; $env:WSL_UTF8='1'
$mutex=New-Object Threading.Mutex($false,'Local\HermesPodmanWSL')
$locked=$false
try {
    try { $locked=$mutex.WaitOne(120000) } catch [Threading.AbandonedMutexException] { $locked=$true }
    if (-not $locked) { throw 'Другой батник Hermes ещё работает.' }
    $podman=Get-HermesPodman
    $machines=Invoke-HermesExternal $podman @('machine','list','--format','json') | ConvertFrom-Json
    if (-not @($machines | Where-Object Name -eq $Machine).Count) {
        Write-Host (Invoke-HermesExternal $podman @('machine','init','--rootful','--memory','8192',$Machine))
    }
    $info=@(Invoke-HermesExternal $podman @('machine','inspect',$Machine) | ConvertFrom-Json)[0]
    if (-not $info.Rootful) { throw 'Машина уже существует в rootless-режиме. Для этого проекта создайте отдельную rootful-машину; существующие данные не переключаются автоматически.' }
    if ($info.State -ne 'running') { Write-Host (Invoke-HermesExternal $podman @('machine','start','--update-connection=false',$Machine)) }
    $connection="$Machine-root"
    $running=(Invoke-HermesExternal $podman @('--connection',$connection,'ps','-q')).Trim()
    $distro="podman-$Machine"
    $old=Invoke-HermesExternal 'wsl.exe' @('-d',$distro,'-u','root','--','sh','-c','test ! -f /etc/wsl.conf || cat /etc/wsl.conf')
    $text=$old.Replace("`r`n","`n")
    $options='metadata,uid=10000,gid=10000'
    $section=[regex]::Match($text,'(?ms)^\[automount\][^\n]*\n(?<body>.*?)(?=^\[|\z)')
    if ($section.Success) {
        $block=$section.Value
        $optionLine=[regex]::Match($block,'(?m)^\s*options\s*=\s*"?(?<value>[^"\r\n]*)"?\s*$')
        if ($optionLine.Success) {
            $extra=@($optionLine.Groups['value'].Value.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notmatch '^(metadata|uid=|gid=)' })
            $all=(@($options)+$extra) -join ','
            $block=$block.Replace($optionLine.Value,('options="'+$all+'"'))
        } else { $block=$block.TrimEnd()+"`noptions=`"$options`"`n" }
        $text=$text.Substring(0,$section.Index)+$block+$text.Substring($section.Index+$section.Length)
    } else { $text=$text.TrimEnd()+"`n`n[automount]`noptions=`"$options`"`n" }
    if ($text.Trim() -ne $old.Trim()) {
        if ($running) { throw 'Остановите контейнеры этой машины перед изменением настроек диска. Данные не изменены.' }
        $encoded=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($text+"`n"))
        $command="if test -f /etc/wsl.conf; then cp -n /etc/wsl.conf /etc/wsl.conf.before-hermes-local; fi; printf '%s' '$encoded' | base64 -d > /etc/wsl.conf"
        Write-Host (Invoke-HermesExternal 'wsl.exe' @('-d',$distro,'-u','root','--','sh','-c',$command))
        Write-Host (Invoke-HermesExternal $podman @('machine','stop',$Machine))
        Write-Host (Invoke-HermesExternal $podman @('machine','start','--update-connection=false',$Machine))
    }
    Write-Host "Готово: $Machine; подключение $connection. Другие машины не изменены."
    Write-Host 'Лимит памяти WSL общий: задайте memory=8GB в %USERPROFILE%\.wslconfig. Для LAN нужен networkingMode=mirrored и enable-lan.cmd. См. README.md.'
} catch { Write-Host "Ошибка: $($_.Exception.Message)"; exit 1 }
finally { if ($locked) { $mutex.ReleaseMutex() }; $mutex.Dispose() }
