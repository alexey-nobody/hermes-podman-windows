param(
    [ValidateSet('Start','Stop','Status','Network','Terminal','Build')][string]$Action = 'Start',
    [Parameter(Mandatory=$true)][string]$InstanceDir,
    [switch]$BackgroundWorker
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
$ProjectRoot = (Get-Item -LiteralPath (Join-Path $PSScriptRoot '..')).FullName
$InstanceDir = (Get-Item -LiteralPath $InstanceDir).FullName
$null = Assert-HermesChildPath -Parent (Join-Path $ProjectRoot 'instances') -Child $InstanceDir
$settings = Get-HermesSettings -Directory $InstanceDir
$Machine = $settings.HERMES_MACHINE
$Connection = "$Machine-root"
$Distro = "podman-$Machine"
$Instance = $settings.HERMES_INSTANCE
$env:CONTAINERS_MACHINE_PROVIDER = 'wsl'
$env:WSL_UTF8 = '1'
$LogPath = Join-Path $InstanceDir 'hermes-launcher.log'
if (Test-Path -LiteralPath (Join-Path $InstanceDir '.creating')) { throw 'Создание или копирование экземпляра не завершено. См. журнал .local/create-*.log.' }

# An interactive terminal must run in the visible console, not in the worker.
if ($Action -eq 'Terminal') {
    $podmanExe = Get-HermesPodman
    & $podmanExe --remote --connection $Connection exec --user hermes $Instance /usr/bin/true
    if ($LASTEXITCODE -ne 0) { Write-Host 'Сначала запустите start.cmd этого экземпляра.'; exit 1 }
    Write-Host 'Терминал Hermes: /workspace. exit закрывает только терминал.'
    & $podmanExe --remote --connection $Connection exec -it --user hermes --workdir /workspace $Instance /usr/bin/bash --login -i
    exit $LASTEXITCODE
}
function Show-HermesSummary {
    param($View)
    Write-Host ''
    Write-Host '  HERMES SUITE' -ForegroundColor Cyan
    Write-Host ('  ' + ('-' * 66)) -ForegroundColor DarkGray
    if ($View.Action -eq 'Start') {
        Write-Host '  ГОТОВО — сервисы запущены' -ForegroundColor Green
        Write-Host "  Экземпляр: $($View.Instance)    WSL2: $($View.Machine)"
        Write-Host "  Память WSL2: до $($View.Memory), общая для всех экземпляров" -ForegroundColor DarkGray
        Write-Host ''
        Write-Host '  [OK] WebUI    [OK] Dashboard    [OK] Gateway' -ForegroundColor Green
        Write-Host '  [OK] Файлы, SQLite, DDGS и установка пакетов' -ForegroundColor Green
        Write-Host ''
        Write-Host '  На этом компьютере' -ForegroundColor Cyan
        Write-Host "  WebUI       http://localhost:$($View.WebPort)"
        Write-Host "  Dashboard   http://localhost:$($View.DashboardPort)"
        Write-Host "  Сайты       http://localhost:$($View.SitePort) (после запуска сайта)"
        if (@($View.LanIssues).Count) {
            Write-Host ''
            Write-Host '  [!] LAN требует внимания' -ForegroundColor Yellow
            foreach ($issue in @($View.LanIssues)) { Write-Host "  $issue" -ForegroundColor Yellow }
        } elseif (@($View.Addresses).Count) {
            Write-Host ''
            Write-Host '  [OK] LAN настроена, проверка по IP с этого ПК пройдена' -ForegroundColor Green
        }
        foreach ($address in @($View.Addresses)) {
            Write-Host ''
            Write-Host "  В локальной сети — $($address.Address)" -ForegroundColor Cyan
            Write-Host "  WebUI       http://$($address.Address):$($View.WebPort)"
            Write-Host "  Dashboard   http://$($address.Address):$($View.DashboardPort)"
            Write-Host "  Сайты       http://$($address.Address):$($View.SitePort) (после запуска сайта)"
            if (-not $address.Ready) { Write-Host '  Нет ответа по этому IP. См. предупреждение LAN выше.' -ForegroundColor Yellow }
        }
        if (-not @($View.Addresses).Count) { Write-Host '  Активная локальная сеть не найдена.' -ForegroundColor Yellow }
        Write-Host ''
        Write-Host '  Окно можно закрыть. Остановка: stop.cmd' -ForegroundColor DarkGray
    } elseif ($View.Action -eq 'Stop') {
        Write-Host "  ОСТАНОВЛЕНО — $($View.Instance)" -ForegroundColor Green
        if ($View.Others) { Write-Host "  WSL2 продолжает работу: $($View.Others)" -ForegroundColor Yellow }
        else { Write-Host '  Машина WSL2 остановлена. Рабочая память освобождается.' }
        Write-Host '  Все данные в папке data сохранены.' -ForegroundColor DarkGray
    } else {
        Write-Host '  LAN настроена для этого экземпляра' -ForegroundColor Green
        Write-Host "  TCP-порты: $($View.Ports)"
        Write-Host "  Частные сети: $($View.Subnets)"
    }
    Write-Host ('  ' + ('-' * 66)) -ForegroundColor DarkGray
    Write-Host "  Журнал: $LogPath" -ForegroundColor DarkGray
    Write-Host ''
}

# Keep the machine's forwarding processes independent of the visible terminal.
if (-not $BackgroundWorker) {
    $caption = switch ($Action) { Start {'Запускаю Hermes и проверяю сервисы...'} Stop {'Останавливаю Hermes...'} Network {'Настраиваю доступ из локальной сети...'} Build {'Собираю общий образ Hermes...'} default {'Проверяю состояние Hermes...'} }
    Write-Host "`n  $caption" -ForegroundColor Cyan
    $launch = @{FilePath="$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"; WindowStyle='Hidden'; PassThru=$true; WorkingDirectory=$InstanceDir; ArgumentList="-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Action $Action -InstanceDir `"$InstanceDir`" -BackgroundWorker"}
    if ($Action -eq 'Network') {
        Write-Host '  Для изменения правил брандмауэра Windows запросит права администратора.' -ForegroundColor DarkGray
        $launch.Verb = 'RunAs'
    }
    try { $child = Start-Process @launch }
    catch {
        Write-Host "  Не удалось выполнить действие: $($_.Exception.Message)" -ForegroundColor Red
        if ($Action -eq 'Network') {
            Write-Host '  LAN не настроена: нужны права администратора и подтверждение запроса Windows.' -ForegroundColor Yellow
            Write-Host '  Для локальной работы используйте start.cmd. Настройку LAN можно выполнить позже.' -ForegroundColor Yellow
        }
        exit 1
    }
    $null = $child.Handle; $child.WaitForExit()
    $child.Refresh()
    if (Test-Path -LiteralPath $LogPath) {
        if ($child.ExitCode -eq 0) {
            $lines = @(Get-Content -LiteralPath $LogPath -Tail 40 -Encoding UTF8)
            $viewLine = $lines | Where-Object { $_ -like 'HERMES_VIEW:*' } | Select-Object -Last 1
            if ($viewLine) { Show-HermesSummary ($viewLine.Substring(12) | ConvertFrom-Json) }
            else { $lines | Where-Object { $_ -like 'HERMES_RESULT:*' } | Select-Object -Last 1 | ForEach-Object { Write-Host ($_.Substring(14).Trim()) } }
        } else {
            Get-Content -LiteralPath $LogPath -Tail 20
            if ($Action -eq 'Network') {
                Write-Host '  Настройка LAN не завершена. Нужны права администратора; подробности в журнале.' -ForegroundColor Yellow
                Write-Host '  Локальный запуск доступен через start.cmd.' -ForegroundColor Yellow
            }
        }
    }
    exit $child.ExitCode
}

function Invoke-External {
    param([string]$Exe, [string[]]$Argv)
    $ErrorActionPreference = 'Continue'
    $output = @(& $Exe @Argv 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "$Exe failed: $($output -join "`n")" }
    return ($output -join "`n")
}
function Podman { param([string[]]$Argv) Invoke-External -Exe $script:PodmanExe -Argv $Argv }
function Remote { param([string[]]$Argv) Podman -Argv (@('--remote','--connection',$script:Connection) + $Argv) }
function MachineState {
    $info = @(Podman -Argv @('machine','inspect',$script:Machine) | ConvertFrom-Json)[0]
    return $info.State
}
function Get-LanAddresses {
    foreach ($network in @(Get-NetIPConfiguration -ErrorAction SilentlyContinue | Where-Object IPv4DefaultGateway)) {
        $profile = Get-NetConnectionProfile -InterfaceIndex $network.InterfaceIndex -ErrorAction SilentlyContinue
        if ($profile.NetworkCategory -ne 'Private') { continue }
        foreach ($address in @($network.IPv4Address)) {
            if ($address.IPAddress -match '^(127\.|169\.254\.)') { continue }
            $bytes = [Net.IPAddress]::Parse($address.IPAddress).GetAddressBytes()
            $bits = [int]$address.PrefixLength
            $subnet = for ($i=0; $i -lt 4; $i++) {
                $mask = if ($bits -ge 8) {255} elseif ($bits -le 0) {0} else { (255 -shl (8-$bits)) -band 255 }
                $bytes[$i] -band $mask
                $bits -= 8
            }
            [pscustomobject]@{Address=$address.IPAddress; Subnet=($subnet -join '.')+'/'+$address.PrefixLength}
        }
    }
}
function Enable-Lan {
    $subnets = @(Get-LanAddresses | Select-Object -ExpandProperty Subnet -Unique)
    if (-not $subnets.Count) { throw 'No private LAN found. Set your trusted home network to Private in Windows settings.' }
    $ruleName = "Hermes-$script:Instance-LAN"
    $portNumbers = @($script:settings.HERMES_GATEWAY_PORT,$script:settings.HERMES_WEBUI_PORT,$script:settings.HERMES_DASHBOARD_PORT,$script:settings.HERMES_SITE_PORT)
    $windowsRule = @{Direction='Inbound'; Action='Allow'; Protocol='TCP'; LocalPort=$portNumbers; RemoteAddress=$subnets; Profile='Private'; Enabled='True'}
    if (Get-NetFirewallRule -Name $ruleName -ErrorAction SilentlyContinue) { Set-NetFirewallRule -Name $ruleName @windowsRule | Out-Null }
    else { New-NetFirewallRule -Name $ruleName -DisplayName "Hermes $script:Instance LAN" @windowsRule | Out-Null }
    $wslRule = @{Direction='Inbound'; Action='Allow'; Protocol='TCP'; LocalPorts=$portNumbers; RemoteAddresses=$subnets; Profiles='Private'; Enabled='True'}
    # Host rules are mirrored into Hyper-V as read-only entries. Use a distinct
    # name for the explicit WSL rule instead of trying to edit that projection.
    $wslRuleName = "$ruleName-WSL"
    if (Get-NetFirewallHyperVRule -Name $wslRuleName -ErrorAction SilentlyContinue) { Set-NetFirewallHyperVRule -Name $wslRuleName @wslRule | Out-Null }
    else { New-NetFirewallHyperVRule -Name $wslRuleName -DisplayName "Hermes $script:Instance WSL LAN" -VMCreatorId '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}' @wslRule | Out-Null }
    Write-Host ('HERMES_VIEW:' + (@{Action='Network';Instance=$script:Instance;Ports=($portNumbers -join ', ');Subnets=($subnets -join ', ')} | ConvertTo-Json -Compress))
}
function Show-StartResult {
    $issues = @()
    $addresses = @(foreach ($address in @(Get-LanAddresses)) {
        $ready = $true
        foreach ($port in @($script:WebPort,$script:DashboardPort)) {
            try { $response = Invoke-WebRequest "http://$($address.Address):$port/" -UseBasicParsing -TimeoutSec 3; if ($response.StatusCode -ne 200) { $ready=$false } }
            catch { $ready=$false }
        }
        @{Address=$address.Address;Ready=$ready}
    })
    $memory = 'настроенного лимита'
    $mirrored = $false
    $config = Join-Path $env:USERPROFILE '.wslconfig'
    if (Test-Path -LiteralPath $config) {
        foreach ($line in Get-Content -LiteralPath $config) {
            if ($line -match '^\s*memory\s*=\s*(\S+)') { $memory=$Matches[1] }
            if ($line -match '^\s*networkingMode\s*=\s*mirrored\s*$') { $mirrored=$true }
        }
    }
    if (-not $mirrored) { $issues += 'В .wslconfig не включён networkingMode=mirrored. Инструкция: README.md, раздел LAN.' }
    if (-not $addresses.Count) { $issues += 'Не найдена частная LAN. Проверьте подключение и профиль сети Windows: Частная.' }
    try {
        # With one active instance and shared ports, an existing Hermes LAN
        # rule also covers this instance; do not report a false missing rule.
        $sharedPorts = @($script:settings.HERMES_GATEWAY_PORT,$script:WebPort,$script:DashboardPort,$script:SitePort)
        $rule = Get-NetFirewallRule -Name 'Hermes-*-LAN' -ErrorAction SilentlyContinue | Where-Object {
            $_.Enabled -eq 'True' -and $_.Profile -match 'Private'
        } | Where-Object {
            $candidatePorts = @($_ | Get-NetFirewallPortFilter | Select-Object -ExpandProperty LocalPort)
            @($sharedPorts | Where-Object { $_ -notin $candidatePorts }).Count -eq 0
        } | Select-Object -First 1
        $allowedPorts = @($rule | Get-NetFirewallPortFilter | Select-Object -ExpandProperty LocalPort)
        $requiredPorts = @($script:settings.HERMES_GATEWAY_PORT,$script:WebPort,$script:DashboardPort,$script:SitePort)
        $missing = @($requiredPorts | Where-Object { $_ -notin $allowedPorts })
        if (-not $rule -or $rule.Enabled -ne 'True' -or $missing.Count) {
            $issues += 'Нет активного правила для этих портов. Запустите enable-lan.cmd (потребуются права администратора).'
        }
    } catch { $issues += 'Не удалось проверить брандмауэр. Запустите enable-lan.cmd или проверьте правила вручную.' }
    if (@($addresses | Where-Object { -not $_.Ready }).Count) {
        $issues += 'LAN-IP не отвечает. После изменения режима WSL нужен полный перезапуск WSL; см. README.md.'
    }
    Write-Host ('HERMES_VIEW:' + (@{Action='Start';Instance=$script:Instance;Machine=$script:Machine;Memory=$memory;WebPort=$script:WebPort;DashboardPort=$script:DashboardPort;SitePort=$script:SitePort;Addresses=$addresses;LanIssues=$issues} | ConvertTo-Json -Compress -Depth 4))
}
function Start-Compose {
    for ($attempt=1; $attempt -le 13; $attempt++) {
        try {
            Write-Host (Podman -Argv @('--connection',$script:Connection,'compose','-f',(Join-Path $InstanceDir 'compose.yaml'),'up','-d'))
            return
        } catch {
            # Mirrored networking can briefly retain reservations after restart.
            # Never stop another process or change ports to resolve a conflict.
            if ($_.Exception.Message -notmatch 'address already in use' -or $attempt -eq 13) { throw }
            $listeners = @(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Where-Object { $_.LocalPort -in @([int]$script:settings.HERMES_GATEWAY_PORT,[int]$script:WebPort,[int]$script:DashboardPort,[int]$script:SitePort) })
            if ($listeners.Count) { throw }
            Write-Host "Port bind failed; retry $attempt/12 in 5 seconds."
            Start-Sleep -Seconds 5
        }
    }
}
function Check-PortConflicts {
    $ids = (Remote -Argv @('ps','-q')).Trim()
    if (-not $ids) { return }
    $containers = Remote -Argv (@('inspect') + @($ids -split '\s+')) | ConvertFrom-Json
    $wanted = @($settings.HERMES_GATEWAY_PORT,$WebPort,$DashboardPort,$SitePort)
    foreach ($container in $containers) {
        if ($container.Name.TrimStart('/') -eq $Instance) { continue }
        foreach ($port in $container.HostConfig.PortBindings.PSObject.Properties) {
            foreach ($binding in @($port.Value)) {
                if ([string]$binding.HostPort -in $wanted) {
                    throw "Порт $($binding.HostPort) занят контейнером $($container.Name). Остановите его батником stop.cmd или выберите другие порты."
                }
            }
        }
    }
}

function CheckInstance {
    $exists = Remote -Argv @('ps','-a','--filter',"name=^$script:Instance$",'--format','{{.Names}}')
    if ($exists.Trim() -eq $script:Instance) {
        $info = @(Remote -Argv @('inspect',$script:Instance) | ConvertFrom-Json)[0]
        $source = @($info.Mounts | Where-Object Destination -eq '/opt/data')[0].Source
        if ($source -ne $script:DataPath) {
            throw "Container $script:Instance belongs to another data folder. Set a unique HERMES_INSTANCE in .env."
        }
    }
}
function CheckHealth {
    $ready = $false
    for ($attempt = 0; $attempt -lt 40; $attempt++) {
        try {
            $status = Remote -Argv @('exec',$script:Instance,'sh','-c','if test -S /var/run/supervisor/supervisor.sock; then /opt/supervisor/bin/supervisorctl -c /etc/supervisor/supervisord.conf status; fi; exit 0')
            $running = @($status -split "`n" | Where-Object { $_ -match '^hermes-(dashboard|gateway|webui)\s+RUNNING\b' })
            if ($running.Count -eq 3) {
                foreach ($port in @($script:WebPort,$script:DashboardPort)) {
                    $response = Invoke-WebRequest "http://127.0.0.1:$port/" -UseBasicParsing -TimeoutSec 5
                    if ($response.StatusCode -ne 200) { throw "HTTP check failed on $port" }
                }
                $ready = $true
                break
            }
        } catch { $lastFailure = $_.Exception.Message }
        Start-Sleep -Seconds 2
    }
    if (-not $ready) { throw "Hermes did not become ready. $lastFailure" }
    $check = @'
import sqlite3, tempfile, fcntl
from pathlib import Path
from ddgs import DDGS
import os, sys
package_root = Path(os.environ['PIP_TARGET'])
assert str(package_root) in sys.path, 'Persistent Python packages are not on sys.path'
with tempfile.TemporaryDirectory(dir=package_root, prefix='.launcher-check-'):
    pass
from hermes_cli.config import ensure_hermes_home
ensure_hermes_home()
for root in ['/opt/data', '/workspace']:
    with tempfile.TemporaryDirectory(dir=root, prefix='.launcher-check-') as folder:
        with (Path(folder)/'lock').open('w') as lock:
            fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        connection = sqlite3.connect(str(Path(folder)/'check.db'))
        connection.execute('CREATE TABLE check_table(id INTEGER)')
        connection.execute('INSERT INTO check_table VALUES (1)')
        connection.commit()
        assert connection.execute('PRAGMA integrity_check').fetchone()[0] == 'ok'
        connection.close()
print('Hermes directories, file locks, SQLite, DDGS and persistent packages: OK')
'@
    foreach ($runtimePython in @('/opt/hermes/.venv/bin/python','/opt/hermes-webui/venv/bin/python')) {
        Write-Host "Checking Python runtime: $runtimePython"
        Write-Host (Remote -Argv @('exec','--user','hermes',$script:Instance,$runtimePython,'-c',$check))
    }
    Write-Host $status
    Write-Host "WebUI: http://localhost:$script:WebPort"
    Write-Host "Dashboard: http://localhost:$script:DashboardPort"
}

$lockHeld = $false
$transcript = $false
$exitCode = 0
try {
    Start-Transcript -Path $LogPath -Append | Out-Null
    $transcript = $true
    $PodmanExe = Get-HermesPodman
    foreach ($name in $settings.Keys) { [Environment]::SetEnvironmentVariable($name,$settings[$name],'Process') }
    $env:HERMES_INSTANCE_DIR = ConvertTo-HermesLinuxPath $InstanceDir
    $env:HERMES_PROJECT_DIR = ConvertTo-HermesLinuxPath $ProjectRoot
    $DataPath = "$env:HERMES_INSTANCE_DIR/data"
    $DriveMount = ($env:HERMES_INSTANCE_DIR -split '/')[0..2] -join '/'
    $WebPort = $settings.HERMES_WEBUI_PORT
    $DashboardPort = $settings.HERMES_DASHBOARD_PORT
    $SitePort = $settings.HERMES_SITE_PORT
    # Serialize launchers from different Hermes folders sharing this machine.
    $mutex = New-Object System.Threading.Mutex($false,'Local\HermesPodmanWSL')
    try { $lockHeld = $mutex.WaitOne(120000) } catch [System.Threading.AbandonedMutexException] { $lockHeld = $true }
    if (-not $lockHeld) { throw 'Another Hermes launcher is still working. Retry shortly.' }
    if ($Action -eq 'Network') { Enable-Lan; return }
    $state = MachineState
    if ($Action -in @('Start','Build')) {
        if ($state -ne 'running') { Write-Host (Podman -Argv @('machine','start','--update-connection=false',$Machine)) }
        $ready = $false
        for ($attempt = 0; $attempt -lt 30; $attempt++) {
            try { $null = Remote -Argv @('info','--format','{{.Host.Hostname}}'); $ready = $true; break } catch { Start-Sleep -Seconds 1 }
        }
        if (-not $ready) { throw 'WSL Podman did not become reachable.' }
        $mountOptions = Invoke-External -Exe 'wsl.exe' -Argv @('-d',$Distro,'-u','root','--','findmnt','-n','-o','OPTIONS',$DriveMount)
        foreach ($required in @('metadata','uid=10000','gid=10000')) {
            if (-not $mountOptions.Contains($required)) { throw "Missing WSL mount option $required. See README.md." }
        }
        $localData = Join-Path $InstanceDir 'data'
        if (-not (Test-Path -LiteralPath $localData)) { New-Item -ItemType Directory -Path $localData | Out-Null }
        if (-not (Test-Path -LiteralPath (Join-Path $localData 'config.yaml')) -and @(Get-ChildItem -LiteralPath $localData -Force).Count -gt 0) {
            throw 'Data folder is not empty but config.yaml is missing. Restore the config before starting.'
        }
        # Create this from Windows so a new bind source inherits the WSL UID,
        # instead of Podman creating it as root before the entrypoint runs.
        $localWorkspace = Join-Path $localData 'workspace'
        if (-not (Test-Path -LiteralPath $localWorkspace)) { New-Item -ItemType Directory -Path $localWorkspace | Out-Null }
        CheckInstance
        if ($Action -eq 'Build') {
            Write-Host (Podman -Argv @('--connection',$Connection,'compose','-f',(Join-Path $InstanceDir 'compose.yaml'),'build','hermes'))
            Write-Host 'HERMES_RESULT: Общий образ собран. Примените его через start.cmd.'
            return
        }
        Check-PortConflicts
        Start-Compose
        CheckHealth
        Show-StartResult
    } elseif ($Action -eq 'Stop') {
        if ($state -eq 'running') {
            CheckInstance
            Write-Host (Remote -Argv @('stop','--ignore','--time','60',$Instance))
            $others = (Remote -Argv @('ps','--format','{{.Names}}')).Trim()
            if ($others) {
                Write-Host "WSL stays running for other containers: $others"
            } else {
                Write-Host (Podman -Argv @('machine','stop',$Machine))
            }
        } else { $others = '' }
        Write-Host ('HERMES_VIEW:' + (@{Action='Stop';Instance=$Instance;Others=($others -replace "`n",', ')} | ConvertTo-Json -Compress))
    } else {
        Write-Host "Machine: $Machine; state: $state; instance: $Instance"
        if ($state -eq 'running') {
            $inventory = Remote -Argv @('ps','-a','--format','{{.Names}} {{.Status}}')
            Write-Host "HERMES_RESULT: $Machine / $state ; $($inventory -replace "`n",' ; ')"
        } else { Write-Host "HERMES_RESULT: $Machine / $state" }
    }
} catch {
    Write-Host "ERROR: $($_.Exception.Message)"
    $exitCode = 1
} finally {
    if ($lockHeld) { $mutex.ReleaseMutex() }
    if ($mutex) { $mutex.Dispose() }
    if ($transcript) { Stop-Transcript | Out-Null }
}
exit $exitCode
