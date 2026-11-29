param(
    [switch]$PauseOnExit
)

$ErrorActionPreference = 'Stop'

$kitLogDir = Join-Path $env:LOCALAPPDATA "RemoteKit"
New-Item -ItemType Directory -Path $kitLogDir -Force | Out-Null
$logPath = Join-Path $kitLogDir "remote-kit-setup.log"
$tsMsiLog = Join-Path $kitLogDir "tailscale-msi.log"
$rdMsiLog = Join-Path $kitLogDir "rustdesk-msi.log"
$privateConfigPath = Join-Path $PSScriptRoot "RemoteKit.private.json"

$tsUrl = "https://pkgs.tailscale.com/stable/tailscale-setup-latest-amd64.msi"
$rdUrl = "https://github.com/rustdesk/rustdesk/releases/download/1.5.3/rustdesk-1.5.3-x86_64.msi"
$tsExe = "C:\Program Files\Tailscale\tailscale.exe"
$rdExe = "C:\Program Files\RustDesk\rustdesk.exe"
$rdServiceName = "RustDesk"
$tsServiceName = "Tailscale"
$tomlPath = "C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\RustDesk\config\RustDesk2.toml"
$fwRuleName = "Allow RustDesk Direct IP - Tailscale and LAN"

$script:logLines = New-Object System.Collections.Generic.List[string]
function Log([string]$msg, [string]$color = "Gray") {
    $ts = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $line = "[$ts] $msg"
    $script:logLines.Add($line)
    Write-Host $line -ForegroundColor $color
}

function Save-Log {
    try {
        $script:logLines | Set-Content -Path $logPath -Encoding UTF8
    } catch {}
}

function Get-LocalLanCidrs {
    $cidrs = New-Object System.Collections.Generic.List[string]
    $ips = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {
        $_.InterfaceAlias -match '^(Wi-Fi|Ethernet)' -and
        $_.InterfaceAlias -notmatch 'vEthernet|Tailscale|Loopback|wgpia|WireGuard' -and
        $_.IPAddress -and
        $_.IPAddress -notlike '169.254.*' -and
        $_.IPAddress -notlike '127.*'
    }

    foreach ($item in $ips) {
        try {
            $bytes = [System.Net.IPAddress]::Parse($item.IPAddress).GetAddressBytes()
            if ($bytes.Length -ne 4) { continue }
            $ipInt = ([uint64]$bytes[0] -shl 24) -bor ([uint64]$bytes[1] -shl 16) -bor ([uint64]$bytes[2] -shl 8) -bor [uint64]$bytes[3]

            # Exclude CGNAT 100.64.0.0/10 just in case
            if (($ipInt -band [uint64]0xFFC00000L) -eq [uint64]0x64400000L) { continue }

            $prefix = [int]$item.PrefixLength
            if ($prefix -lt 8 -or $prefix -gt 32) { continue }

            $mask = ([uint64]0xFFFFFFFFL -shl (32 - $prefix)) -band [uint64]0xFFFFFFFFL
            $netInt = $ipInt -band $mask
            $o1 = ($netInt -shr 24) -band 0xFF
            $o2 = ($netInt -shr 16) -band 0xFF
            $o3 = ($netInt -shr 8) -band 0xFF
            $o4 = $netInt -band 0xFF
            $cidr = "$o1.$o2.$o3.$o4/$prefix"
            if (-not $cidrs.Contains($cidr)) {
                $cidrs.Add($cidr)
            }
        } catch {}
    }

    return @($cidrs)
}

function Set-TomlSectionKeys {
    param(
        [string]$Content,
        [hashtable]$TopLevelKeys,
        [hashtable]$OptionsKeys
    )

    $lines = @()
    if (-not [string]::IsNullOrEmpty($Content)) {
        $lines = $Content -split "`r?`n"
    }

    $topLines = New-Object System.Collections.Generic.List[string]
    $sectionOrder = New-Object System.Collections.Generic.List[string]
    $sections = @{}
    $currentSection = $null

    foreach ($line in $lines) {
        if ($line -match '^\s*\[([^\]]+)\]\s*$') {
            $currentSection = $matches[1].Trim()
            if (-not $sections.ContainsKey($currentSection)) {
                $sections[$currentSection] = New-Object System.Collections.Generic.List[string]
                $sectionOrder.Add($currentSection)
            }
        } elseif ($null -eq $currentSection) {
            $topLines.Add($line)
        } else {
            $sections[$currentSection].Add($line)
        }
    }

    while ($topLines.Count -gt 0 -and [string]::IsNullOrWhiteSpace($topLines[$topLines.Count - 1])) {
        $topLines.RemoveAt($topLines.Count - 1)
    }

    foreach ($k in $TopLevelKeys.Keys) {
        $val = $TopLevelKeys[$k]
        $newLine = "$k = '$val'"
        $found = $false
        for ($i = 0; $i -lt $topLines.Count; $i++) {
            if ($topLines[$i] -match ("^\s*" + [regex]::Escape($k) + "\s*=")) {
                $topLines[$i] = $newLine
                $found = $true
                break
            }
        }
        if (-not $found) {
            $topLines.Add($newLine)
        }
    }

    if (-not $sections.ContainsKey("options")) {
        $sections["options"] = New-Object System.Collections.Generic.List[string]
        $sectionOrder.Add("options")
    }

    $optLines = $sections["options"]
    while ($optLines.Count -gt 0 -and [string]::IsNullOrWhiteSpace($optLines[$optLines.Count - 1])) {
        $optLines.RemoveAt($optLines.Count - 1)
    }

    foreach ($k in $OptionsKeys.Keys) {
        $val = $OptionsKeys[$k]
        $newLine = "$k = '$val'"
        $found = $false
        for ($i = 0; $i -lt $optLines.Count; $i++) {
            if ($optLines[$i] -match ("^\s*" + [regex]::Escape($k) + "\s*=")) {
                $optLines[$i] = $newLine
                $found = $true
                break
            }
        }
        if (-not $found) {
            $optLines.Add($newLine)
        }
    }

    $out = New-Object System.Collections.Generic.List[string]
    foreach ($l in $topLines) { $out.Add($l) }
    foreach ($sec in $sectionOrder) {
        if ($out.Count -gt 0) { $out.Add("") }
        $out.Add("[$sec]")
        foreach ($l in $sections[$sec]) { $out.Add($l) }
    }

    return (($out -join "`r`n").TrimEnd() + "`r`n")
}

function Get-InstallerMsi {
    param(
        [string]$FileName,
        [string]$Url,
        [string]$TempPath
    )

    $localCache = Join-Path (Join-Path $PSScriptRoot "installers") $FileName
    if (Test-Path $localCache) {
        $cachedItem = Get-Item $localCache
        if ($cachedItem.Length -ge 10MB) {
            Log "Using bundled installer: $localCache ($([math]::Round($cachedItem.Length / 1MB, 2)) MB)" "Cyan"
            return $localCache
        }
    }

    Log "Downloading $FileName from $Url..." "Cyan"
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -Uri $Url -OutFile $TempPath -UseBasicParsing -TimeoutSec 180
    $dlItem = Get-Item $TempPath
    if ($dlItem.Length -lt 10MB) {
        throw "Downloaded file '$TempPath' is unexpectedly small ($($dlItem.Length) bytes)."
    }
    Log "Downloaded $FileName ($([math]::Round($dlItem.Length / 1MB, 2)) MB)" "Green"
    return $TempPath
}

function Install-MsiQuiet {
    param(
        [string]$MsiPath,
        [string]$MsiLog,
        [string]$Label
    )

    Log "Installing $Label silently..." "Yellow"
    $args = "/i `"$MsiPath`" /qn /norestart /L*v `"$MsiLog`""
    $proc = Start-Process -FilePath "msiexec.exe" -ArgumentList $args -Wait -PassThru
    Log "$Label msiexec exit code: $($proc.ExitCode)"
    if ($proc.ExitCode -notin @(0, 3010)) {
        throw "$Label installation failed with exit code $($proc.ExitCode). Check $MsiLog."
    }
}

$exitCode = 0
$privateAuthKey = $null
$privateRdPassword = $null
$plainPw = $null
$escapedPw = $null

try {
    Write-Host "======================================================================" -ForegroundColor Cyan
    Write-Host "     PLUG-AND-PLAY TAILSCALE + RUSTDESK REMOTE SETUP (HOST + CLIENT)  " -ForegroundColor White
    Write-Host "======================================================================" -ForegroundColor Cyan
    Write-Host " Computer Name : $env:COMPUTERNAME" -ForegroundColor Gray
    Write-Host " Log File      : $logPath" -ForegroundColor Gray
    Write-Host "======================================================================`n" -ForegroundColor Cyan

    Log "Starting Setup-RemoteKit.ps1 on $env:COMPUTERNAME"

    # 1. Admin check
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        Log "ERROR: Administrator privileges required. Double-click Run-RemoteKit.bat." "Red"
        $exitCode = 1
        return
    }

    # 2. Optional local pre-flight guard hook (gitignored *.local.ps1 for host-specific safety checks)
    $localPreHook = Join-Path $PSScriptRoot "Setup-RemoteKit.local.ps1"
    if (Test-Path $localPreHook) {
        $continueSetup = & $localPreHook
        if ($continueSetup -eq $false) {
            Log "Aborted safely by local pre-flight hook." "Yellow"
            $exitCode = 0
            return
        }
    }

    # 3. Load optional personal USB config (RemoteKit.private.json)
    $privateConfigFound = Test-Path $privateConfigPath
    if ($privateConfigFound) {
        try {
            $priv = Get-Content -Path $privateConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($priv.tailscaleAuthKey -and -not ($priv.tailscaleAuthKey.Trim().StartsWith("PASTE_"))) {
                $privateAuthKey = $priv.tailscaleAuthKey.Trim()
            }
            if ($priv.rustdeskPassword -and -not ($priv.rustdeskPassword.Trim().StartsWith("PASTE_"))) {
                $privateRdPassword = $priv.rustdeskPassword
            }
        } catch {
            Log "WARN: Failed to parse RemoteKit.private.json ($($_.Exception.Message)); falling back to interactive prompts." "Yellow"
        }
    }
    $hasAuthKey = -not [string]::IsNullOrWhiteSpace($privateAuthKey)
    $hasPrivatePw = -not [string]::IsNullOrEmpty($privateRdPassword)
    Log "PrivateConfigFound=$privateConfigFound, HasAuthKey=$hasAuthKey, HasRustDeskPassword=$hasPrivatePw" "Cyan"

    # 4. Detect local LAN CIDRs + build allowed CIDR list
    $lanCidrs = Get-LocalLanCidrs
    $allowedCidrs = @("100.64.0.0/10") + $lanCidrs
    $whitelistStr = $allowedCidrs -join ","
    Log "Allowed Direct-IP CIDRs: $whitelistStr" "Cyan"

    # 5. Install & configure Tailscale
    if (-not (Test-Path $tsExe)) {
        $tsMsi = Get-InstallerMsi -FileName "tailscale-setup-latest-amd64.msi" -Url $tsUrl -TempPath (Join-Path $env:TEMP "tailscale-setup-latest-amd64.msi")
        Install-MsiQuiet -MsiPath $tsMsi -MsiLog $tsMsiLog -Label "Tailscale"

        for ($i = 0; $i -lt 15; $i++) {
            if ((Test-Path $tsExe) -and (Get-Service -Name $tsServiceName -ErrorAction SilentlyContinue)) { break }
            Start-Sleep -Seconds 1
        }
    } else {
        Log "Tailscale already installed at $tsExe" "Green"
    }

    $tsSvc = Get-Service -Name $tsServiceName -ErrorAction SilentlyContinue
    if (-not $tsSvc) { throw "Tailscale service not found after installation." }
    Set-Service -Name $tsServiceName -StartupType Automatic
    if ($tsSvc.Status -ne 'Running') {
        Start-Service -Name $tsServiceName
        Start-Sleep -Seconds 2
    }

    $tsStatus = $null
    try {
        $tsStatus = (& $tsExe status --json 2>$null | Out-String) | ConvertFrom-Json
    } catch {}

    $needLogin = (-not $tsStatus) -or ($tsStatus.BackendState -ne 'Running') -or (-not $tsStatus.Self.TailscaleIPs)
    if ($needLogin) {
        $loggedIn = $false
        if ($hasAuthKey) {
            Log "Joining Tailscale unattended via auth key..." "Cyan"
            & $tsExe login --auth-key="$privateAuthKey" --unattended --timeout=25s 2>&1 | Out-Null
            $privateAuthKey = $null

            for ($i = 0; $i -lt 5; $i++) {
                try {
                    $tsStatus = (& $tsExe status --json 2>$null | Out-String) | ConvertFrom-Json
                    if ($tsStatus -and $tsStatus.BackendState -eq 'Running' -and $tsStatus.Self.TailscaleIPs) {
                        $loggedIn = $true
                        break
                    }
                } catch {}
                Start-Sleep -Seconds 2
            }
            if ($loggedIn) {
                Log "Tailscale joined automatically via auth key." "Green"
            } else {
                Log "WARN: Tailscale auth key in RemoteKit.private.json failed or expired; falling back to browser sign-in..." "Yellow"
            }
        }

        if (-not $loggedIn) {
            Write-Host "`n[ACTION NEEDED] Opening Tailscale sign-in in your browser..." -ForegroundColor Yellow
            Write-Host "Please sign in and click 'Connect' in your browser (waiting up to 3 minutes)..." -ForegroundColor Yellow
            Log "Triggering interactive tailscale login..."
            Start-Process -FilePath $tsExe -ArgumentList "login" -WindowStyle Hidden

            for ($i = 0; $i -lt 90; $i++) {
                Start-Sleep -Seconds 2
                try {
                    $tsStatus = (& $tsExe status --json 2>$null | Out-String) | ConvertFrom-Json
                    if ($tsStatus -and $tsStatus.BackendState -eq 'Running' -and $tsStatus.Self.TailscaleIPs) {
                        $loggedIn = $true
                        break
                    }
                } catch {}
            }
            if (-not $loggedIn) {
                throw "Timed out waiting for Tailscale sign-in. Run Run-RemoteKit.bat again after signing into Tailscale."
            }
            Log "Tailscale sign-in completed." "Green"
        }
    } else {
        Log "Tailscale already signed in and Running." "Green"
    }
    $privateAuthKey = $null

    # Ensure Tailscale adapter is Private & unattended mode enabled (never run bare 'tailscale up')
    try {
        $tsProfile = Get-NetConnectionProfile -InterfaceAlias "Tailscale" -ErrorAction SilentlyContinue
        if ($tsProfile -and $tsProfile.NetworkCategory -ne 'Private') {
            Set-NetConnectionProfile -InterfaceAlias "Tailscale" -NetworkCategory Private -ErrorAction SilentlyContinue
            Log "Set Tailscale network adapter profile to Private."
        }
    } catch {}

    & $tsExe set --unattended 2>&1 | Out-Null
    Log "Configured Tailscale unattended mode (tailscale set --unattended)." "Green"

    # 6. Install RustDesk 1.5.3
    $rdSvc = Get-Service -Name $rdServiceName -ErrorAction SilentlyContinue
    if (-not (Test-Path $rdExe) -or -not $rdSvc) {
        $rdMsi = Get-InstallerMsi -FileName "rustdesk-1.5.3-x86_64.msi" -Url $rdUrl -TempPath (Join-Path $env:TEMP "rustdesk-1.5.3-x86_64.msi")
        Install-MsiQuiet -MsiPath $rdMsi -MsiLog $rdMsiLog -Label "RustDesk 1.5.3"

        for ($i = 0; $i -lt 15; $i++) {
            $rdSvc = Get-Service -Name $rdServiceName -ErrorAction SilentlyContinue
            if ($rdSvc) { break }
            Start-Sleep -Seconds 1
        }
        if (-not $rdSvc) { throw "RustDesk service did not appear after installation." }
    } else {
        Log "RustDesk already installed at $rdExe" "Green"
    }

    Set-Service -Name $rdServiceName -StartupType Automatic
    & sc.exe failure $rdServiceName reset= 86400 actions= restart/5000/restart/15000/restart/60000 | Out-Null
    & sc.exe failureflag $rdServiceName 1 | Out-Null
    Log "Configured RustDesk Windows SCM crash auto-restart (5s / 15s / 60s)."

    $rdSvc = Get-Service -Name $rdServiceName
    if ($rdSvc.Status -ne 'Running') {
        Start-Service -Name $rdServiceName
    }
    for ($i = 0; $i -lt 5; $i++) {
        if (Test-Path $tomlPath) { break }
        Start-Sleep -Seconds 1
    }

    # 7. Resolve permanent RustDesk password (from RemoteKit.private.json or single interactive prompt)
    if ($hasPrivatePw) {
        $plainPw = $privateRdPassword
        $privateRdPassword = $null
        Log "Using permanent RustDesk password from RemoteKit.private.json." "Cyan"
    } else {
        Write-Host "`n--- Permanent RustDesk Password ---" -ForegroundColor Yellow
        Write-Host "Enter a permanent password to connect TO this PC (or press Enter to set it later in the RustDesk app)." -ForegroundColor Gray
        while ($true) {
            $sec1 = Read-Host "Permanent RustDesk password (input hidden)" -AsSecureString
            $bstr1 = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec1)
            $p1 = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr1)
            [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr1)

            if ([string]::IsNullOrEmpty($p1)) {
                Log "Skipped permanent password prompt (user can set in RustDesk -> Settings -> Security)." "Yellow"
                break
            }

            $sec2 = Read-Host "Confirm password" -AsSecureString
            $bstr2 = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec2)
            $p2 = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr2)
            [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr2)

            if ($p1 -cne $p2) {
                Write-Host "[!] Passwords did not match. Please try again (or press Enter to skip)." -ForegroundColor Red
                $p1 = $null
                $p2 = $null
                continue
            }

            $plainPw = $p1
            $p1 = $null
            $p2 = $null
            break
        }
    }
    $hasPassword = -not [string]::IsNullOrEmpty($plainPw)

    # 8. Configure RustDesk2.toml cleanly (Direct IP only, hardware codec, unattended password mode)
    Log "Updating RustDesk2.toml (Direct IP only, hardware codec, unattended auth, whitelist)..."
    Stop-Service -Name $rdServiceName -Force -ErrorAction Stop
    Start-Sleep -Seconds 2

    $tomlDir = Split-Path $tomlPath -Parent
    if (-not (Test-Path $tomlDir)) {
        New-Item -ItemType Directory -Path $tomlDir -Force | Out-Null
    }

    $existingToml = ""
    if (Test-Path $tomlPath) {
        $bakPath = "$tomlPath.bak"
        if (-not (Test-Path $bakPath)) {
            Copy-Item -Path $tomlPath -Destination $bakPath -Force
            Log "Backed up original RustDesk2.toml to $bakPath"
        }
        $existingToml = [System.IO.File]::ReadAllText($tomlPath, [System.Text.Encoding]::UTF8)
    }

    $topKeys = [ordered]@{
        "rendezvous_server" = "127.0.0.1"
    }
    $optKeys = [ordered]@{
        "direct-server"               = "Y"
        "custom-rendezvous-server"    = "127.0.0.1"
        "whitelist"                   = $whitelistStr
        "enable-hwcodec"              = "Y"
        "approve-mode"                = "password"
        "allow-logon-screen-password" = "Y"
    }
    if ($hasPassword) {
        $optKeys["verification-method"] = "use-permanent-password"
    }

    $newToml = Set-TomlSectionKeys -Content $existingToml -TopLevelKeys $topKeys -OptionsKeys $optKeys
    $utf8NoBom = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($tomlPath, $newToml, $utf8NoBom)

    Start-Service -Name $rdServiceName
    Start-Sleep -Seconds 3

    $pwSet = $false
    if ($hasPassword) {
        try {
            $escapedPw = $plainPw.Replace('"', '\"')
            $pwProc = Start-Process -FilePath $rdExe -ArgumentList "--password `"$escapedPw`"" -PassThru -WindowStyle Hidden
            $exited = $pwProc.WaitForExit(15000)
            if ($exited -and $pwProc.ExitCode -eq 0) {
                Log "Permanent RustDesk password configured via CLI." "Green"
                $pwSet = $true
            } else {
                Log "WARN: RustDesk --password returned exit=$($pwProc.ExitCode) (exited=$exited). Set password manually in RustDesk -> Settings -> Security if needed." "Yellow"
            }
        } catch {
            Log "WARN: Could not set password via CLI: $($_.Exception.Message)" "Yellow"
        } finally {
            $plainPw = $null
            $escapedPw = $null
        }

        Log "Restarting RustDesk service so unattended password settings reload cleanly..."
        Restart-Service -Name $rdServiceName -Force
        Start-Sleep -Seconds 4
    } else {
        Start-Sleep -Seconds 1
    }
    Log "RustDesk service ready with hardened config." "Green"

    # 9. Harden Windows Firewall for RustDesk ONLY
    Log "Configuring scoped Windows Firewall rule for RustDesk..."
    $existingRdRules = Get-NetFirewallApplicationFilter -Program "*rustdesk*" -ErrorAction SilentlyContinue |
        Get-NetFirewallRule -ErrorAction SilentlyContinue
    foreach ($r in $existingRdRules) {
        if ($r.DisplayName -ne $fwRuleName -and $r.Direction -eq 'Inbound' -and $r.Action -eq 'Allow' -and $r.Enabled -eq 'True') {
            Disable-NetFirewallRule -Name $r.Name -ErrorAction Stop
            Log "Disabled broad RustDesk inbound rule: $($r.DisplayName) (Profile=$($r.Profile))"
        }
    }

    $priorScoped = Get-NetFirewallRule -DisplayName $fwRuleName -ErrorAction SilentlyContinue
    if ($priorScoped) {
        $priorScoped | Remove-NetFirewallRule -ErrorAction Stop
    }

    $null = New-NetFirewallRule `
        -DisplayName $fwRuleName `
        -Direction Inbound `
        -Action Allow `
        -Program $rdExe `
        -Protocol TCP `
        -LocalPort 21118 `
        -Profile Private `
        -RemoteAddress $allowedCidrs `
        -Enabled True `
        -ErrorAction Stop
    Log "Created scoped firewall rule '$fwRuleName' (TCP 21118, Private, $whitelistStr)." "Green"

    # 10. Gather final live connection info
    $tsStatusFinal = (& $tsExe status --json 2>$null | Out-String) | ConvertFrom-Json
    $tsIpv4 = @($tsStatusFinal.Self.TailscaleIPs | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' }) | Select-Object -First 1
    $dnsFull = if ($tsStatusFinal.Self.DNSName) { $tsStatusFinal.Self.DNSName.TrimEnd('.') } else { $env:COMPUTERNAME.ToLower() }
    $dnsShort = ($dnsFull -split '\.')[0]

    $rdSvcFinal = Get-Service -Name $rdServiceName -ErrorAction SilentlyContinue
    $listen21118 = @(Get-NetTCPConnection -LocalPort 21118 -State Listen -ErrorAction SilentlyContinue).Count -gt 0
    $lanIps = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {
        $_.InterfaceAlias -match '^(Wi-Fi|Ethernet)' -and $_.InterfaceAlias -notmatch 'vEthernet|Tailscale|Loopback|wgpia|WireGuard' -and $_.IPAddress -notlike '169.254.*'
    } | Select-Object -ExpandProperty IPAddress)

    Log "Verification: TailscaleIP=$tsIpv4, MagicDNS=$dnsFull, RustDeskSvc=$($rdSvcFinal.Status), TCP21118=$listen21118, PasswordSet=$pwSet"

    Write-Host "`n======================================================================" -ForegroundColor Green
    Write-Host "                      SETUP COMPLETE - READY TO CONNECT               " -ForegroundColor White
    Write-Host "======================================================================" -ForegroundColor Green
    Write-Host "  Connect in RustDesk using ANY of these:" -ForegroundColor Cyan
    Write-Host "    1) Computer Name (anywhere) : $dnsShort" -ForegroundColor Yellow
    Write-Host "       (or full MagicDNS)       : $dnsFull" -ForegroundColor Gray
    Write-Host "    2) Tailscale IP  (anywhere) : $tsIpv4" -ForegroundColor Yellow
    if ($lanIps.Count -gt 0) {
        Write-Host "    3) Home LAN IP   (local)    : $($lanIps -join ', ')" -ForegroundColor Gray
    }
    Write-Host "" -ForegroundColor White
    Write-Host "  Service Status : RustDesk=$($rdSvcFinal.Status) | TCP 21118 Listening=$listen21118" -ForegroundColor White
    Write-Host "  Allowed IPs    : $whitelistStr" -ForegroundColor Gray
    if (-not $pwSet) {
        Write-Host "  [!] Reminder   : Set your permanent password in RustDesk -> Settings -> Security" -ForegroundColor Yellow
    }
    Write-Host "  [Tip] For unattended PCs, disable Key Expiry at:" -ForegroundColor Gray
    Write-Host "        https://login.tailscale.com/admin/machines" -ForegroundColor Gray
    Write-Host "======================================================================`n" -ForegroundColor Green
} catch {
    Log "FATAL ERROR: $($_.Exception.Message)" "Red"
    $exitCode = 1
} finally {
    $privateAuthKey = $null
    $privateRdPassword = $null
    $plainPw = $null
    $escapedPw = $null
    [GC]::Collect()
    Save-Log
    if ($PauseOnExit) {
        Read-Host "Press Enter to close"
    }
}
exit $exitCode
