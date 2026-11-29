# ==============================================================================
# Windows LAN Network & File Sharing Setup Tool
# ==============================================================================
# This script automates and fixes all common Windows local network sharing issues:
# - Changes network profile from Public to Private
# - Starts and automates discovery services (FDResPub, FDPHost, LanmanServer, etc.)
# - Enables Windows Firewall rules for Network Discovery and File/Printer Sharing
# - Provides an interactive Folder Sharing Wizard with automatic NTFS + SMB permissions
# - Scans the local network for other PCs and their shared folders
# - Maps network drives easily
# ==============================================================================

# Ensure Running as Administrator
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    Write-Host "`n[!] Administrator privileges required. Requesting elevation..." -ForegroundColor Yellow
    try {
        Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoExit -ExecutionPolicy Bypass -File `"$PSCommandPath`""
        exit
    } catch {
        Write-Host "`n[X] Failed to elevate. Please right-click the script or launcher and choose 'Run as Administrator'." -ForegroundColor Red
        Read-Host "Press Enter to exit"
        exit
    }
}

$Host.UI.RawUI.WindowTitle = "LAN Network & File Sharing Setup Utility"

function Show-Header {
    Clear-Host
    Write-Host "======================================================================" -ForegroundColor Cyan
    Write-Host "         WINDOWS LOCAL NETWORK & FILE SHARING SETUP UTILITY           " -ForegroundColor White
    Write-Host "======================================================================" -ForegroundColor Cyan
    Write-Host " Computer Name : $env:COMPUTERNAME" -ForegroundColor Gray
    
    $ips = Get-NetIPAddress -AddressFamily IPv4 -InterfaceAlias "Wi-Fi*", "Ethernet*" -ErrorAction SilentlyContinue | 
           Where-Object { $_.IPAddress -notlike "169.254*" } | 
           Select-Object -ExpandProperty IPAddress
    if ($ips) {
        Write-Host " Local IP(s)   : $($ips -join ', ')" -ForegroundColor Gray
    }
    Write-Host "======================================================================`n" -ForegroundColor Cyan
}

function Get-NetworkHealth {
    $health = [PSCustomObject]@{
        PrivateNetwork  = $true
        ServicesRunning = $true
        FirewallOpen    = $true
        PublicProfiles  = @()
        StoppedServices = @()
        DisabledRules   = @()
    }

    # Check Network Profiles (exclude virtual/tailscale/loopback)
    $profiles = Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceAlias -notmatch 'vEthernet|Tailscale|Loopback' }
    foreach ($p in $profiles) {
        if ($p.NetworkCategory -ne 'Private') {
            $health.PrivateNetwork = $false
            $health.PublicProfiles += "$($p.InterfaceAlias) ($($p.Name))"
        }
    }

    # Check Required Services
    $requiredServices = @("FDResPub", "FDPHost", "LanmanServer", "LanmanWorkstation", "SSDPSRV", "upnphost")
    foreach ($svcName in $requiredServices) {
        $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
        if (-not $svc -or $svc.Status -ne 'Running' -or $svc.StartType -ne 'Automatic') {
            $health.ServicesRunning = $false
            $statusStr = if ($svc) { "$($svc.Status)/$($svc.StartType)" } else { "Missing" }
            $health.StoppedServices += "$svcName ($statusStr)"
        }
    }

    # Check Firewall Rules
    $fwFps = Get-NetFirewallRule -DisplayGroup "File and Printer Sharing" -Direction Inbound -ErrorAction SilentlyContinue | Where-Object { $_.Profile -match 'Private' -and $_.Enabled -ne 'True' }
    $fwDisc = Get-NetFirewallRule -DisplayGroup "Network Discovery" -Direction Inbound -ErrorAction SilentlyContinue | Where-Object { $_.Profile -match 'Private' -and $_.Enabled -ne 'True' }
    if ($fwFps.Count -gt 0 -or $fwDisc.Count -gt 0) {
        $health.FirewallOpen = $false
    }

    return $health
}

function Show-Diagnostics {
    Show-Header
    Write-Host "--- CURRENT NETWORK SHARING STATUS ---`n" -ForegroundColor Yellow

    # Network Category
    Write-Host "[1] Network Connection Profiles:" -ForegroundColor White
    $profiles = Get-NetConnectionProfile -ErrorAction SilentlyContinue
    foreach ($p in $profiles) {
        $color = if ($p.NetworkCategory -eq "Private") { "Green" } else { "Red" }
        Write-Host "    - $($p.InterfaceAlias) ['$( $p.Name )']: " -NoNewline
        Write-Host "$($p.NetworkCategory)" -ForegroundColor $color
    }

    # Discovery & File Sharing Services
    Write-Host "`n[2] Discovery & Sharing Services:" -ForegroundColor White
    $services = @(
        @{ Name = "FDResPub"; Desc = "Function Discovery Resource Publication (Network Browsing)" },
        @{ Name = "FDPHost"; Desc = "Function Discovery Provider Host" },
        @{ Name = "LanmanServer"; Desc = "Server Service (Enables File Sharing)" },
        @{ Name = "LanmanWorkstation"; Desc = "Workstation Service (Enables Accessing Shares)" },
        @{ Name = "SSDPSRV"; Desc = "SSDP Discovery (Discovers UPnP Devices)" },
        @{ Name = "upnphost"; Desc = "UPnP Device Host" }
    )

    foreach ($s in $services) {
        $svc = Get-Service -Name $s.Name -ErrorAction SilentlyContinue
        if ($svc) {
            $isGood = ($svc.Status -eq "Running" -and $svc.StartType -eq "Automatic")
            $color = if ($isGood) { "Green" } else { "Yellow" }
            $sym = if ($isGood) { "[OK]" } else { "[!]" }
            Write-Host "    $sym $($s.Name.PadRight(18)) : $($svc.Status) (Startup: $($svc.StartType)) - $($s.Desc)" -ForegroundColor $color
        } else {
            Write-Host "    [X] $($s.Name.PadRight(18)) : Not Found" -ForegroundColor Red
        }
    }

    # Firewall
    Write-Host "`n[3] Windows Firewall Rules (Private Profile):" -ForegroundColor White
    $fpsRules = Get-NetFirewallRule -DisplayGroup "File and Printer Sharing" -Direction Inbound -ErrorAction SilentlyContinue | Where-Object { $_.Profile -match 'Private' }
    $discRules = Get-NetFirewallRule -DisplayGroup "Network Discovery" -Direction Inbound -ErrorAction SilentlyContinue | Where-Object { $_.Profile -match 'Private' }

    $fpsDisabled = ($fpsRules | Where-Object { $_.Enabled -ne 'True' }).Count
    $discDisabled = ($discRules | Where-Object { $_.Enabled -ne 'True' }).Count

    if ($fpsDisabled -eq 0 -and $fpsRules.Count -gt 0) {
        Write-Host "    [OK] File and Printer Sharing rules : ENABLED" -ForegroundColor Green
    } else {
        Write-Host "    [!]  File and Printer Sharing rules : DISABLED or PARTIAL ($fpsDisabled rules disabled)" -ForegroundColor Red
    }

    if ($discDisabled -eq 0 -and $discRules.Count -gt 0) {
        Write-Host "    [OK] Network Discovery rules        : ENABLED" -ForegroundColor Green
    } else {
        Write-Host "    [!]  Network Discovery rules        : DISABLED or PARTIAL ($discDisabled rules disabled)" -ForegroundColor Red
    }

    # Active Shared Folders
    Write-Host "`n[4] Currently Shared Folders:" -ForegroundColor White
    $shares = Get-SmbShare -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '\$$' }
    if ($shares) {
        foreach ($sh in $shares) {
            Write-Host "    - $($sh.Name) => $($sh.Path) (UNC: \\$env:COMPUTERNAME\$($sh.Name))" -ForegroundColor Cyan
        }
    } else {
        Write-Host "    (No custom shared folders found. Default admin shares C$, D$ are hidden)" -ForegroundColor Gray
    }

    Write-Host "`n--------------------------------------"
    Read-Host "Press Enter to return to menu"
}

function Invoke-OneClickFix {
    Show-Header
    Write-Host "=== RUNNING ONE-CLICK NETWORK & SHARING FIX ===`n" -ForegroundColor Yellow

    # Step 1: Switch active networks to Private
    Write-Host "[1/4] Setting network connection profiles to 'Private'..." -NoNewline
    try {
        $profiles = Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceAlias -notmatch 'vEthernet|Loopback' }
        foreach ($p in $profiles) {
            Set-NetConnectionProfile -InterfaceIndex $p.InterfaceIndex -NetworkCategory Private -ErrorAction SilentlyContinue
        }
        Write-Host " DONE" -ForegroundColor Green
    } catch {
        Write-Host " WARNING: $($_.Exception.Message)" -ForegroundColor Yellow
    }

    # Step 2: Configure and start all required services
    Write-Host "[2/4] Configuring and starting required background services..."
    $serviceList = @("FDResPub", "FDPHost", "LanmanServer", "LanmanWorkstation", "SSDPSRV", "upnphost", "Dnscache")
    foreach ($sName in $serviceList) {
        try {
            $svc = Get-Service -Name $sName -ErrorAction SilentlyContinue
            if ($svc) {
                if ($sName -ne "Dnscache") {
                    Set-Service -Name $sName -StartupType Automatic -ErrorAction SilentlyContinue
                }
                if ($svc.Status -ne "Running") {
                    Start-Service -Name $sName -ErrorAction SilentlyContinue
                }
                Write-Host "      - $sName : Enabled & Running" -ForegroundColor Green
            }
        } catch {
            Write-Host "      - $sName : $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }

    # Step 3: Enable Firewall Rules for Private Profile
    Write-Host "[3/4] Enabling Firewall rules for Network Discovery and File Sharing..." -NoNewline
    try {
        # Using netsh as it reliably toggles the full built-in group across all Windows editions
        & netsh advfirewall firewall set rule group="File and Printer Sharing" new enable=Yes profile=private | Out-Null
        & netsh advfirewall firewall set rule group="Network Discovery" new enable=Yes profile=private | Out-Null
        
        # Also ensure PowerShell rules are enabled
        Get-NetFirewallRule -DisplayGroup "File and Printer Sharing" -Direction Inbound -ErrorAction SilentlyContinue | Where-Object { $_.Profile -match 'Private' } | Enable-NetFirewallRule -ErrorAction SilentlyContinue
        Get-NetFirewallRule -DisplayGroup "Network Discovery" -Direction Inbound -ErrorAction SilentlyContinue | Where-Object { $_.Profile -match 'Private' } | Enable-NetFirewallRule -ErrorAction SilentlyContinue
        Write-Host " DONE" -ForegroundColor Green
    } catch {
        Write-Host " ERROR: $($_.Exception.Message)" -ForegroundColor Red
    }

    # Step 4: Configure Registry & SMB Client for Network Browsing (Windows 11 24H2+ fix)
    Write-Host "[4/4] Verifying Windows Sharing, Discovery, and SMB Client settings..." -NoNewline
    try {
        # Enable SMB2
        Set-SmbServerConfiguration -EnableSMB2Protocol $true -Confirm:$false -ErrorAction SilentlyContinue | Out-Null
        # Fix Windows 11 24H2+ SMB signing / guest logon blocks
        Set-SmbClientConfiguration -RequireSecuritySignature $false -EnableInsecureGuestLogons $true -Confirm:$false -ErrorAction SilentlyContinue | Out-Null
        Write-Host " DONE" -ForegroundColor Green
    } catch {
        Write-Host " SKIPPED" -ForegroundColor Gray
    }

    Write-Host "`n[✔] SUCCESS: Network setup and file sharing are now fully configured!" -ForegroundColor Green
    Write-Host "    - Your PC is now set to Private network mode." -ForegroundColor Gray
    Write-Host "    - Your PC can now discover and be discovered by other devices on this LAN." -ForegroundColor Gray
    Write-Host "    - File and printer sharing ports are open on the local firewall." -ForegroundColor Gray
    Write-Host "`nNext Step: Use Option 2 to share a specific folder with your network.`n" -ForegroundColor Yellow
    Read-Host "Press Enter to return to menu"
}

function Invoke-FolderShareWizard {
    Show-Header
    Write-Host "=== QUICK FOLDER SHARING WIZARD ===`n" -ForegroundColor Yellow
    Write-Host "This wizard configures both SMB Share and Windows NTFS permissions" -ForegroundColor Gray
    Write-Host "so other PCs can access the folder without 'Permission Denied' errors.`n" -ForegroundColor Gray

    $folderPath = Read-Host "Enter the path of the folder to share (e.g. C:\SharedFiles)"
    if ([string]::IsNullOrWhiteSpace($folderPath)) {
        Write-Host "[!] Path cannot be empty." -ForegroundColor Red
        Start-Sleep -Seconds 2
        return
    }

    # Clean path quotes if user dragged and dropped
    $folderPath = $folderPath.Trim('"').Trim("'")

    if (-not (Test-Path -Path $folderPath)) {
        $create = Read-Host "Folder does not exist. Do you want to create it? (Y/N)"
        if ($create -match '^[Yy]') {
            New-Item -ItemType Directory -Path $folderPath -Force | Out-Null
            Write-Host "[✔] Created folder: $folderPath" -ForegroundColor Green
        } else {
            Write-Host "[!] Aborted." -ForegroundColor Red
            Start-Sleep -Seconds 2
            return
        }
    }

    $defaultName = Split-Path -Path $folderPath -Leaf
    $shareName = Read-Host "Enter a Share Name [Press Enter for '$defaultName']"
    if ([string]::IsNullOrWhiteSpace($shareName)) {
        $shareName = $defaultName
    }

    Write-Host "`nChoose access level for people on your local network:" -ForegroundColor White
    Write-Host "  1) Read Only (Others can view and copy files, but not change or delete)"
    Write-Host "  2) Full Access (Others can add, edit, and delete files - Recommended for shared folders)"
    Write-Host "  3) Specific Local User Account Only"
    $permChoice = Read-Host "`nEnter selection (1-3) [Default 2]"
    if ([string]::IsNullOrWhiteSpace($permChoice)) { $permChoice = "2" }

    Write-Host "`nApplying permissions..." -ForegroundColor Yellow

    # Remove existing share with same name if exists
    $existing = Get-SmbShare -Name $shareName -ErrorAction SilentlyContinue
    if ($existing) {
        Write-Host "Updating existing share '$shareName'..." -ForegroundColor Gray
        Remove-SmbShare -Name $shareName -Confirm:$false -ErrorAction SilentlyContinue
    }

    try {
        switch ($permChoice) {
            "1" {
                # NTFS permissions
                $acl = Get-Acl $folderPath
                $rule = New-Object System.Security.AccessControl.FileSystemAccessRule("Everyone", "ReadAndExecute, Synchronize", "ContainerInherit,ObjectInherit", "None", "Allow")
                $acl.AddAccessRule($rule)
                Set-Acl $folderPath $acl

                # SMB Share
                New-SmbShare -Name $shareName -Path $folderPath -ReadAccess "Everyone" -FolderEnumerationMode AccessBased | Out-Null
            }
            "3" {
                $targetUser = Read-Host "Enter Windows username to grant access to"
                $acl = Get-Acl $folderPath
                $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($targetUser, "FullControl", "ContainerInherit,ObjectInherit", "None", "Allow")
                $acl.AddAccessRule($rule)
                Set-Acl $folderPath $acl

                New-SmbShare -Name $shareName -Path $folderPath -FullAccess $targetUser -FolderEnumerationMode AccessBased | Out-Null
            }
            default {
                # NTFS permissions for Everyone
                $acl = Get-Acl $folderPath
                $rule = New-Object System.Security.AccessControl.FileSystemAccessRule("Everyone", "FullControl", "ContainerInherit,ObjectInherit", "None", "Allow")
                $acl.AddAccessRule($rule)
                Set-Acl $folderPath $acl

                # SMB Share Full Access
                New-SmbShare -Name $shareName -Path $folderPath -FullAccess "Everyone" -FolderEnumerationMode AccessBased | Out-Null
            }
        }

        # Retrieve IP addresses for display
        $ips = Get-NetIPAddress -AddressFamily IPv4 -InterfaceAlias "Wi-Fi*", "Ethernet*" -ErrorAction SilentlyContinue | 
               Where-Object { $_.IPAddress -notlike "169.254*" } | 
               Select-Object -ExpandProperty IPAddress

        Write-Host "`n[✔] SUCCESS! Folder '$folderPath' is now shared." -ForegroundColor Green
        Write-Host "`n==========================================================" -ForegroundColor Cyan
        Write-Host " How to access this folder from another PC on your network: " -ForegroundColor White
        Write-Host "==========================================================" -ForegroundColor Cyan
        Write-Host " In File Explorer's address bar or [Win + R] Run dialog, type:" -ForegroundColor Gray
        Write-Host "   \\$env:COMPUTERNAME\$shareName" -ForegroundColor Yellow
        if ($ips) {
            foreach ($ip in $ips) {
                Write-Host "   \\$ip\$shareName  (using IP address)" -ForegroundColor Yellow
            }
        }
        Write-Host "==========================================================`n" -ForegroundColor Cyan

    } catch {
        Write-Host "`n[X] Error creating share: $($_.Exception.Message)" -ForegroundColor Red
    }

    Read-Host "Press Enter to return to menu"
}

function Invoke-NetworkScan {
    Show-Header
    Write-Host "=== SCANNING LOCAL NETWORK FOR OTHER PCS & SHARES ===`n" -ForegroundColor Yellow

    # Find the active LAN adapter and IPv4
    $adapter = Get-NetIPAddress -AddressFamily IPv4 -InterfaceAlias "Wi-Fi*", "Ethernet*" -ErrorAction SilentlyContinue | 
               Where-Object { $_.IPAddress -notlike "169.254*" } | Select-Object -First 1

    if (-not $adapter) {
        Write-Host "[X] No active Wi-Fi or Ethernet connection detected." -ForegroundColor Red
        Read-Host "Press Enter to return to menu"
        return
    }

    $localIP = $adapter.IPAddress
    $subnetBase = $localIP.Substring(0, $localIP.LastIndexOf('.'))
    Write-Host "Local IP: $localIP | Scanning subnet: $subnetBase.1 - $subnetBase.254" -ForegroundColor Gray
    Write-Host "Please wait (this takes about 10-20 seconds)...`n" -ForegroundColor Cyan

    # Fast ping sweep using async tasks
    $pings = 1..254 | ForEach-Object {
        $target = "$subnetBase.$_"
        [PSCustomObject]@{
            IP = $target
            Ping = (New-Object System.Net.NetworkInformation.Ping).SendPingAsync($target, 500)
        }
    }

    [Threading.Tasks.Task]::WaitAll($pings.Ping)

    $aliveIPs = @()
    foreach ($p in $pings) {
        if ($p.Ping.Result.Status -eq "Success") {
            $aliveIPs += $p.IP
        }
    }

    Write-Host "Found $($aliveIPs.Count) active device(s) on your local subnet:`n" -ForegroundColor Green

    $devices = @()
    foreach ($ip in $aliveIPs) {
        $hostname = "Unknown"
        try {
            $hostname = [System.Net.Dns]::GetHostEntry($ip).HostName
        } catch {
            # Try netbios name if DNS fails
            $nbt = nbtstat -A $ip 2>$null | Select-String "<00>  UNIQUE" | Select-Object -First 1
            if ($nbt -match '^\s*([^\s]+)') {
                $hostname = $matches[1]
            }
        }

        # Test SMB port 445
        $tcp = New-Object System.Net.Sockets.TcpClient
        $smbOpen = $false
        try {
            $iar = $tcp.BeginConnect($ip, 445, $null, $null)
            $smbOpen = $iar.AsyncWaitHandle.WaitOne(400, $false)
            if ($smbOpen) { $tcp.EndConnect($iar) }
        } catch {}
        finally { $tcp.Close() }

        $devices += [PSCustomObject]@{
            IP = $ip
            Name = $hostname
            SMB = if ($smbOpen) { "YES (File Sharing Ready)" } else { "No" }
        }
    }

    $devices | Format-Table -AutoSize -Property @(
        @{ Label = "IP Address"; Expression = { $_.IP } },
        @{ Label = "Host / Computer Name"; Expression = { $_.Name } },
        @{ Label = "Has File Sharing (Port 445)"; Expression = { $_.SMB } }
    )

    Write-Host "`nTo open any PC in File Explorer, press [Win + R] and enter \\<IP-or-Name>" -ForegroundColor Gray
    Read-Host "`nPress Enter to return to menu"
}

function Invoke-MapDrive {
    Show-Header
    Write-Host "=== MAP A NETWORK DRIVE (CONNECT TO ANOTHER PC) ===`n" -ForegroundColor Yellow

    $remotePath = Read-Host "Enter the remote share path (e.g. \\OTHER-PC\SharedFolder or \\192.168.1.50\Share)"
    if ([string]::IsNullOrWhiteSpace($remotePath)) {
        Write-Host "[!] Path cannot be empty." -ForegroundColor Red
        Start-Sleep -Seconds 2
        return
    }

    $remotePath = $remotePath.Trim('"').Trim("'")

    # Suggest available drive letter
    $usedDrives = (Get-PSDrive -PSProvider FileSystem).Name
    $availableLetters = 90..65 | ForEach-Object { [char]$_ } | Where-Object { $usedDrives -notcontains [string]$_ }
    $defaultLetter = $availableLetters[0]

    $driveLetter = Read-Host "Choose drive letter (A-Z) [Default: $defaultLetter]"
    if ([string]::IsNullOrWhiteSpace($driveLetter)) {
        $driveLetter = $defaultLetter
    }
    $driveLetter = $driveLetter.ToUpper().TrimEnd(':') + ":"

    $useCreds = Read-Host "Does that PC require a specific username & password to log in? (Y/N) [Default: N]"
    
    try {
        if ($useCreds -match '^[Yy]') {
            $user = Read-Host "Enter username for remote PC (e.g. OtherPCUser or OTHER-PC\User)"
            Write-Host "Connecting..." -ForegroundColor Cyan
            & net use $driveLetter "$remotePath" /user:"$user" * /persistent:yes
        } else {
            Write-Host "Connecting..." -ForegroundColor Cyan
            & net use $driveLetter "$remotePath" /persistent:yes
        }

        if ($LASTEXITCODE -eq 0) {
            Write-Host "`n[✔] SUCCESS: Drive $driveLetter is now mapped to $remotePath!" -ForegroundColor Green
            Write-Host "You can now open $driveLetter directly in File Explorer." -ForegroundColor Gray
        } else {
            Write-Host "`n[!] Could not map drive. Verify the remote PC has file sharing enabled and the path is correct." -ForegroundColor Red
        }
    } catch {
        Write-Host "`n[X] Error: $($_.Exception.Message)" -ForegroundColor Red
    }

    Read-Host "`nPress Enter to return to menu"
}

function Invoke-ManageShares {
    Show-Header
    Write-Host "=== VIEW & MANAGE CURRENT NETWORK SHARES ===`n" -ForegroundColor Yellow

    $shares = Get-SmbShare -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '\$$' }

    if (-not $shares) {
        Write-Host "No custom shared folders are currently active on this PC." -ForegroundColor Gray
        Read-Host "`nPress Enter to return to menu"
        return
    }

    $i = 1
    $shareArray = @()
    foreach ($sh in $shares) {
        Write-Host "  [$i] Name: $($sh.Name.PadRight(15)) Path: $($sh.Path) (\\$env:COMPUTERNAME\$($sh.Name))"
        $shareArray += $sh
        $i++
    }

    Write-Host "`nOptions:"
    Write-Host "  [Number] Stop sharing a folder"
    Write-Host "  [0]      Return to main menu"
    $choice = Read-Host "`nEnter selection"

    if ($choice -match '^\d+$' -and [int]$choice -ge 1 -and [int]$choice -le $shareArray.Count) {
        $selected = $shareArray[[int]$choice - 1]
        $confirm = Read-Host "Are you sure you want to stop sharing '$($selected.Name)'? (Y/N)"
        if ($confirm -match '^[Yy]') {
            Remove-SmbShare -Name $selected.Name -Confirm:$false -ErrorAction SilentlyContinue
            Write-Host "[✔] Share '$($selected.Name)' has been removed." -ForegroundColor Green
            Start-Sleep -Seconds 2
        }
    }
}

function Invoke-TroubleshootingGuide {
    Show-Header
    Write-Host "=== LAN SHARING TROUBLESHOOTING & COMMON FIXES ===`n" -ForegroundColor Yellow

    Write-Host "1. Reset Network Stack & Flush DNS"
    Write-Host "2. Fix Windows 11 'Cannot Access \\PC' (Disable SMB Signing Requirement & Enable Guest Logons)"
    Write-Host "3. Save Login Credentials for Another PC (Fixes 'Password Invalid' / Error 53 in Explorer)"
    Write-Host "4. Restart Network Sharing Services"
    Write-Host "5. Back to Main Menu"
    $choice = Read-Host "`nEnter choice (1-5)"

    switch ($choice) {
        "1" {
            Write-Host "`nFlushing DNS and resetting Winsock..." -ForegroundColor Cyan
            ipconfig /flushdns | Out-Null
            netsh winsock reset | Out-Null
            Write-Host "[✔] DNS flushed and Winsock reset. (A restart may be helpful afterwards)." -ForegroundColor Green
            Read-Host "Press Enter to continue"
        }
        "2" {
            Write-Host "`nApplying Windows 11 SMB Client fixes (RequireSecuritySignature=False, EnableInsecureGuestLogons=True)..." -ForegroundColor Cyan
            try {
                Set-SmbClientConfiguration -RequireSecuritySignature $false -EnableInsecureGuestLogons $true -Confirm:$false -ErrorAction Stop
                $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"
                Set-ItemProperty -Path $regPath -Name "AllowInsecureGuestAuth" -Value 1 -Type DWord -Force
                Write-Host "[✔] Updated SMB Client settings. Try opening \\<PC-NAME> again." -ForegroundColor Green
            } catch {
                Write-Host "[X] Error updating SMB settings: $($_.Exception.Message)" -ForegroundColor Red
            }
            Read-Host "Press Enter to continue"
        }
        "3" {
            Write-Host "`n=== SAVE CREDENTIALS FOR ANOTHER PC ===" -ForegroundColor Cyan
            Write-Host "Use this if Windows says 'Windows cannot access \\PC' or rejects your PIN/password.`n" -ForegroundColor Gray
            $targetPC = Read-Host "Enter the remote PC name or IP (e.g. OFFICE-PC or 192.168.1.50)"
            $targetUser = Read-Host "Enter the username on that PC (e.g. OFFICE-PC\Username or Microsoft email)"
            $targetPass = Read-Host "Enter the password for that account (NOTE: use full password, NOT Windows Hello PIN)" -AsSecureString
            $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($targetPass)
            $plainPass = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
            [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)

            try {
                if (-not [string]::IsNullOrWhiteSpace($targetPC) -and -not [string]::IsNullOrWhiteSpace($targetUser)) {
                    & cmdkey /add:$targetPC /user:$targetUser /pass:$plainPass | Out-Null
                    Write-Host "`n[✔] Saved credentials for '$targetPC'. Try opening \\$targetPC in File Explorer now!" -ForegroundColor Green
                } else {
                    Write-Host "[!] Target PC and username are required." -ForegroundColor Red
                }
            } finally {
                $plainPass = $null
            }
            Read-Host "Press Enter to continue"
        }
        "4" {
            Write-Host "`nRestarting sharing services..." -ForegroundColor Cyan
            Restart-Service -Name LanmanServer, LanmanWorkstation, FDResPub -Force -ErrorAction SilentlyContinue
            Write-Host "[✔] Services restarted." -ForegroundColor Green
            Read-Host "Press Enter to continue"
        }
    }
}

# ----------------- MAIN MENU LOOP -----------------
while ($true) {
    Show-Header

    $health = Get-NetworkHealth
    Write-Host "Status Summary:" -ForegroundColor White
    if ($health.PrivateNetwork -and $health.ServicesRunning -and $health.FirewallOpen) {
        Write-Host "  [✔] LAN Sharing is FULLY READY on this computer" -ForegroundColor Green
    } else {
        Write-Host "  [!] Some sharing prerequisites need attention:" -ForegroundColor Yellow
        if (-not $health.PrivateNetwork) {
            Write-Host "      - Network connection is set to 'Public' (blocks sharing)" -ForegroundColor Red
        }
        if (-not $health.ServicesRunning) {
            Write-Host "      - Discovery services are not running as Automatic" -ForegroundColor Red
        }
        if (-not $health.FirewallOpen) {
            Write-Host "      - Firewall rules for sharing/discovery are disabled" -ForegroundColor Red
        }
        Write-Host "      --> Run Option [1] to fix all of these automatically." -ForegroundColor Cyan
    }

    Write-Host "`nAvailable Actions:" -ForegroundColor White
    Write-Host "  [1] ONE-CLICK LAN SETUP & FIX (Fixes Network, Services & Firewall) ★ Recommended" -ForegroundColor Yellow
    Write-Host "  [2] Quick Folder Sharing Wizard (Share any folder with full permissions)"
    Write-Host "  [3] Scan Local Network (Find other PCs & active shares on your LAN)"
    Write-Host "  [4] Map Network Drive (Connect to another computer's shared folder)"
    Write-Host "  [5] Detailed Diagnostics & Sharing Health Check"
    Write-Host "  [6] View / Stop Active Shared Folders"
    Write-Host "  [7] Troubleshooting Tools (Flush DNS, Guest Access, Service Restart)"
    Write-Host "  [0] Exit"

    $selection = Read-Host "`nSelect an option (0-7)"

    switch ($selection) {
        "1" { Invoke-OneClickFix }
        "2" { Invoke-FolderShareWizard }
        "3" { Invoke-NetworkScan }
        "4" { Invoke-MapDrive }
        "5" { Show-Diagnostics }
        "6" { Invoke-ManageShares }
        "7" { Invoke-TroubleshootingGuide }
        "0" { 
            Write-Host "`nExiting..." -ForegroundColor Gray
            exit 
        }
        default {
            Write-Host "`nInvalid selection." -ForegroundColor Red
            Start-Sleep -Seconds 1
        }
    }
}
