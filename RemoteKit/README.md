# Plug-and-Play Tailscale + RustDesk Kit (`RemoteKit`)

A portable, minimal-click setup tool that configures any Windows 10/11 PC for fast, private **RustDesk Direct-IP remote access over Tailscale** (with both **Host** and **Client** enabled, so you can remote *into* the PC and also connect *out* from it).

Both official `.msi` installers download automatically on first run (or you can optionally pre-cache them in `installers\` for offline / zero-wait USB installs).

---

## True Zero-Click Personal USB Mode (Recommended)

Set this up **once** on your personal USB flash drive — after that, every new PC takes **1 double-click + UAC Yes (~20 seconds)** with zero browser logins and zero typing:

1. Copy the entire `RemoteKit` folder onto your personal USB drive.
2. On your **USB drive only**, rename `RemoteKit.private.example.json` to **`RemoteKit.private.json`**.
   *(Never put `RemoteKit.private.json` in a shared network folder or public repository — keep it only on your personal USB drive.)*
3. Generate a **Reusable** Tailscale Auth Key at `https://login.tailscale.com/admin/settings/keys` (90-day max expiry for the key itself; existing joined PCs stay connected).
4. Open `RemoteKit.private.json` on your USB drive and paste:
   - `tailscaleAuthKey`: your reusable Tailscale key
   - `rustdeskPassword`: the permanent RustDesk password you want set automatically
5. On any new Windows PC: plug in the USB drive, double-click **`Run-RemoteKit.bat`**, click **Yes** on the Admin prompt, and walk away!
   *(If a 90-day auth key has expired, the script warns you and automatically falls back to the normal browser sign-in without failing.)*

---

## Standard Interactive Mode (Without `RemoteKit.private.json`)

If `RemoteKit.private.json` isn't present (e.g., running from a shared folder or downloaded copy), `Run-RemoteKit.bat` simply opens the Tailscale browser sign-in and prompts you once for a permanent RustDesk password.

---

## Connecting to the New PC

From any PC, phone, or other device on your Tailscale network:

1. Ensure **Tailscale** is turned on.
2. Open **RustDesk** and enter the new PC's **Computer Name** (e.g., `office-pc`) or its **Tailscale IP** (`100.x.x.x`) in the Remote ID box.
3. Click **Connect**, enter your permanent password, and check **Remember password** + **Add to Favorites** for 1-click access next time.

---

## What the Kit Configures Automatically

- **Tailscale:** Installs stable Windows MSI, joins via auth key (or browser login), enables unattended mode (`--unattended`), and sets the `Tailscale` adapter to `Private` profile.
- **RustDesk `1.5.3`:** Installs silently as an `Automatic` Windows service with crash auto-recovery (`5s / 15s / 60s`), Direct IP (`TCP 21118`), public rendezvous disabled (`127.0.0.1`), hardware codec enabled, unattended password auth (`verification-method = 'use-permanent-password'`, `approve-mode = 'password'`, `allow-logon-screen-password = 'Y'`), and IP whitelist restricted to Tailscale (`100.64.0.0/10`) + that PC's local LAN subnet(s).
- **Scoped Windows Firewall:** Disables the broad `Public` installer inbound rule and creates a `Private`-only inbound rule for `TCP 21118` scoped to Tailscale + local LAN.

---

## Optional Tip
- **Unattended PCs:** On `https://login.tailscale.com/admin/machines`, open `⋯ → Disable key expiry` on the new PC so Tailscale never asks to re-authenticate after 6 months.
- **Logs:** Saved per machine at `%LOCALAPPDATA%\RemoteKit\remote-kit-setup.log`.
