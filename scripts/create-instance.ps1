param(
    [string]$Name,
    [string]$CopyFrom,
    [string]$ContainerName,
    [string]$Machine='hermes-wsl',
    [ValidateRange(1024,65535)][int]$GatewayPort=8642,
    [ValidateRange(1024,65535)][int]$WebPort=8787,
    [ValidateRange(1024,65535)][int]$DashboardPort=9119,
    [ValidateRange(1024,65535)][int]$SitePort=8000,
    [switch]$Worker
)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
$project=(Get-Item -LiteralPath (Join-Path $PSScriptRoot '..')).FullName
$instances=Join-Path $project 'instances'

try {
    if (-not $Name) {
        $Name=Read-Host 'Имя экземпляра (например work, 4b или test-2)'
        Write-Host 'Enter — чистый экземпляр. Для копии введите имя существующего.'
        $CopyFrom=Read-Host 'Копировать из'
        $custom=Read-Host 'Другие порты? [y/N]'
        if ($custom -match '^(y|yes|д|да)$') {
            foreach ($item in @(@('GatewayPort','Gateway',8642),@('WebPort','WebUI',8787),@('DashboardPort','Dashboard',9119),@('SitePort','Сайты',8000))) {
                $answer=Read-Host "$($item[1]) [$($item[2])]"
                if ($answer) { Set-Variable -Name $item[0] -Value ([int]$answer) }
            }
        }
    }
    foreach ($value in @($Name,$CopyFrom) | Where-Object { $_ }) {
        if ($value -notmatch '^[a-z0-9][a-z0-9_.-]{0,48}$' -or $value -match '^(con|prn|aux|nul|com[1-9]|lpt[1-9])($|\.)' -or $value.EndsWith('.')) {
            throw 'Имя: латинские строчные буквы, цифры, точка, дефис или подчёркивание; без путей и пробелов.'
        }
    }
    if (-not $ContainerName) { $ContainerName='hermes-'+$Name.Replace('.','-') }
    if ($ContainerName -notmatch '^[a-z0-9][a-z0-9_-]{0,62}$' -or $Machine -notmatch '^[a-z0-9][a-z0-9_-]{0,62}$') { throw 'Недопустимое имя контейнера или машины.' }
    $ports=@($GatewayPort,$WebPort,$DashboardPort,$SitePort)
    if (@($ports | Where-Object { $_ -lt 1024 -or $_ -gt 65535 }).Count -or @($ports | Select-Object -Unique).Count -ne 4) { throw 'Нужны четыре разных порта в диапазоне 1024–65535.' }
    if (-not $Worker) {
        # Keep any WSL forwarding processes out of the visible creator console.
        $local=Join-Path $project '.local'
        New-Item -ItemType Directory -Path $local -Force | Out-Null
        $log=Join-Path $local ('create-'+[guid]::NewGuid().ToString('N')+'.log')
        $args="-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Worker -Name $Name -ContainerName $ContainerName -Machine $Machine -GatewayPort $GatewayPort -WebPort $WebPort -DashboardPort $DashboardPort -SitePort $SitePort"
        if ($CopyFrom) { $args+=" -CopyFrom $CopyFrom" }
        $child=Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $args -WindowStyle Hidden -PassThru -RedirectStandardOutput $log -RedirectStandardError "$log.err"
        Write-Host 'Создаю экземпляр. Копирование подготовленных данных может занять несколько минут...'
        $null = $child.Handle; $child.WaitForExit(); $child.Refresh()
        Get-Content -LiteralPath $log -Encoding UTF8
        if ($child.ExitCode -ne 0) { Get-Content -LiteralPath "$log.err" -Encoding UTF8; exit $child.ExitCode }
        exit 0
    }
    [Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
    New-Item -ItemType Directory -Path $instances -Force | Out-Null
    $destination=Assert-HermesChildPath -Parent $instances -Child (Join-Path $instances $Name)
    if (Test-Path -LiteralPath $destination) { throw 'Такая папка уже существует. Выберите другое имя; данные не перезаписываются.' }
    foreach ($folder in Get-ChildItem -LiteralPath $instances -Directory) {
        if (Test-Path -LiteralPath (Join-Path $folder.FullName '.env')) {
            $existing=Get-HermesSettings $folder.FullName
            if ($existing.HERMES_INSTANCE -eq $ContainerName) { throw 'Такое имя контейнера уже используется другим экземпляром.' }
        }
    }
    $lock=New-Object Threading.Mutex($false,'Local\HermesPodmanWSL')
    $locked=$false
    try {
        try { $locked=$lock.WaitOne(120000) } catch [Threading.AbandonedMutexException] { $locked=$true }
        if (-not $locked) { throw 'Другой батник Hermes ещё работает.' }
        if ($CopyFrom) {
            $source=Assert-HermesChildPath -Parent $instances -Child (Join-Path $instances $CopyFrom)
            if (Test-Path -LiteralPath (Join-Path $source '.creating')) { throw 'Исходный экземпляр ещё не создан полностью. Копирование отменено.' }
            $sourceSettings=Get-HermesSettings $source
            $podman=Get-HermesPodman
            $env:CONTAINERS_MACHINE_PROVIDER='wsl'; $env:WSL_UTF8='1'
            $copyMachine=$sourceSettings.HERMES_MACHINE
            $info=@(Invoke-HermesExternal $podman @('machine','inspect',$copyMachine) | ConvertFrom-Json)[0]
            if ($info.State -ne 'running') { Write-Host (Invoke-HermesExternal $podman @('machine','start','--update-connection=false',$copyMachine)) }
            $sourceData=Join-Path $source 'data'
            $linuxSource=ConvertTo-HermesLinuxPath $sourceData
            $ids=(Invoke-HermesExternal $podman @('--connection',"$copyMachine-root",'ps','-q')).Trim()
            if ($ids) {
                $running=Invoke-HermesExternal $podman (@('--connection',"$copyMachine-root",'inspect')+@($ids -split '\s+')) | ConvertFrom-Json
                foreach ($container in $running) {
                    foreach ($mount in @($container.Mounts)) {
                        if ($mount.Source -eq $linuxSource -or $mount.Source.StartsWith($linuxSource+'/')) { throw "Сначала остановите исходный экземпляр $CopyFrom через stop.cmd." }
                    }
                }
            }
        }
        New-Item -ItemType Directory -Path (Join-Path $destination 'data') -Force | Out-Null
        # A marker makes interrupted copies explicit and prevents accidental startup.
        $marker=Join-Path $destination '.creating'
        [IO.File]::WriteAllText($marker,'Creation in progress. Do not start this instance.')
        if ($CopyFrom) {
            $linuxDestination=ConvertTo-HermesLinuxPath (Join-Path $destination 'data')
            $cmd='cp -a -- '+(ConvertTo-HermesShellLiteral ($linuxSource+'/.'))+' '+(ConvertTo-HermesShellLiteral $linuxDestination)
            Write-Host (Invoke-HermesExternal 'wsl.exe' @('-d',"podman-$copyMachine",'-u','root','--','sh','-c',$cmd))
        } else {
            Copy-Item -LiteralPath (Join-Path $project 'templates\config.example.yaml') -Destination (Join-Path $destination 'data\config.yaml')
        }
        New-Item -ItemType Directory -Path (Join-Path $destination 'data\workspace') -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $project 'templates\compose.yaml') -Destination (Join-Path $destination 'compose.yaml')
        $envText="HERMES_INSTANCE=$ContainerName`r`nHERMES_MACHINE=$Machine`r`nHERMES_GATEWAY_PORT=$GatewayPort`r`nHERMES_WEBUI_PORT=$WebPort`r`nHERMES_DASHBOARD_PORT=$DashboardPort`r`nHERMES_SITE_PORT=$SitePort`r`n"
        [IO.File]::WriteAllText((Join-Path $destination '.env'),$envText,[Text.Encoding]::ASCII)
        Write-HermesInstanceLaunchers $destination
        $null=Get-HermesSettings $destination
        Remove-Item -LiteralPath $marker
        Write-Host "Создан: $destination"
        Write-Host "Запуск: $destination\start.cmd"
        Write-Host 'После запуска: terminal.cmd → hermes setup. Имя экземпляра не выбирает модель автоматически.'
        if ($CopyFrom) { Write-Host 'Скопирована ВСЯ data, включая ключи, историю и настройки. Это независимая локальная копия.' }
        Write-Host 'Если порты совпадают, одновременно запускайте только один экземпляр.'
    } finally { if ($locked) { $lock.ReleaseMutex() }; $lock.Dispose() }
} catch { Write-Host "Ошибка: $($_.Exception.Message)"; exit 1 }
