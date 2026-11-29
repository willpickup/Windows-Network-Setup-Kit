# Windows Network Setup Kit

A collection of automated Windows 10/11 PowerShell & batch utilities for local network discovery, SMB folder sharing, and plug-and-play private remote access over Tailscale + RustDesk.

---

## Included Utilities

### 1. Windows LAN Network & File Sharing Setup Tool (`Run-NetworkSetup.bat` / `NetworkSetup.ps1`)
An interactive menu-driven utility for configuring and troubleshooting Windows local network sharing:

1. Double-click **`Run-NetworkSetup.bat`** (or right-click it and choose **Run as administrator**).
2. Click **Yes** on the Windows User Account Control (UAC) prompt.
3. Choose **Option `[1]`** to run the **One-Click LAN Setup & Fix**.
4. Choose **Option `[2]`** to share any folder with your network.

| Option | Feature | Description |
|---|---|---|
| **`[1]`** | **One-Click LAN Setup & Fix** | Switches active LAN networks to **Private**, starts & automates discovery services (`FDResPub`, `FDPHost`, `LanmanServer`, `LanmanWorkstation`, `SSDPSRV`, `upnphost`), enables Windows Firewall rules, and configures SMB2 / Windows 11 24H2+ compatibility. |
| **`[2]`** | **Folder Sharing Wizard** | Select or create any folder; automatically configures both **SMB network share** and **Windows NTFS permissions** so other PCs don't get "Access Denied" errors. |
| **`[3]`** | **Scan Local Network** | Scans your local IP range for online PCs and checks if file sharing (SMB port 445) is available on each. |
| **`[4]`** | **Map Network Drive** | Mounts another PC's shared folder as a drive letter (e.g., `Z:`) directly in File Explorer. |
| **`[5]`** | **Diagnostics & Health Check** | Shows real-time status of network profiles, services, firewall rules, and active shares. |
| **`[6]`** | **View / Stop Shares** | Lists all custom shares and lets you stop sharing with one click. |
| **`[7]`** | **Troubleshooting Tools** | Flush DNS / reset Winsock, apply Windows 11 SMB client fixes, save remote credentials (`cmdkey`), or restart sharing services. |

### 2. Quick Network Discovery Fix (`Fix-Network-Discovery.bat`)
A lightweight, one-click script if PCs stop showing up under **File Explorer > Network**:
- Sets `FDResPub` to **Automatic (Delayed Start)** and `fdPHost` to **Automatic**
- Restarts both services and displays current network connection profiles

### 3. Plug-and-Play Tailscale + RustDesk Remote Access Kit (`RemoteKit/`)
A portable setup tool that installs and configures **Tailscale** and **RustDesk (Direct IP over TCP 21118)** with scoped Windows Firewall rules, hardware encoding, and unattended password authentication.
- See **[RemoteKit/README.md](RemoteKit/README.md)** for full instructions and optional zero-click USB setup.

---

## Connecting from Other Computers

Once you configure your PC with the LAN setup tool:
1. On another PC on the same Wi-Fi/Ethernet, open **File Explorer**.
2. In the top address bar (or press `Win + R`), type:
   ```text
   \\YOUR-COMPUTER-NAME\ShareName
   ```
   *(or use the local IP address shown by the tool, e.g., `\\192.168.1.50\ShareName`)*
3. **Tip:** For best results across multiple PCs, run `Run-NetworkSetup.bat` on each PC you want visible in the Windows **Network** tab.

---

## Security Note

- **`NetworkSetup.ps1` is intended for trusted private home or office LANs only.**
- Option `[1]` (and Troubleshooting Option `2`) disables SMB client security signature requirements and enables insecure guest logons (`EnableInsecureGuestLogons` / `AllowInsecureGuestAuth`) to resolve compatibility issues with older devices and Windows 11 24H2+.
- Option `[2]` defaults to `Everyone: Full Access` unless you choose **Option `3` (Specific Local User Account Only)**.
- Do **not** run Option `[1]` on untrusted public networks.
