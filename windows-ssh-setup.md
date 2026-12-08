# Windows SSH setup and passwords

Run the PowerShell commands below on the Windows PC you want to access remotely, unless a step says otherwise.

For automated setup, double-click [Setup-SshServer.cmd](Setup-SshServer.cmd), or run `.\Setup-SshServer.cmd` in PowerShell and accept the administrator prompt. The launcher runs [Setup-SshServer.ps1](Setup-SshServer.ps1) with the required flags. It prompts for a new local account's password, configures `sshd`, and displays local addresses and the public IPv4 address. See [README.md](README.md) for details.

To turn SSH off while keeping the account/password, use `Stop-SshServer.cmd`. To uninstall the server and delete tracked setup-created accounts and their credentials, use `Cleanup-SshServer.cmd`. For an untracked account created by an earlier version, run `.\Cleanup-SshServer.cmd sshuser` as described in the README. Each operation prints a diagnostic log path at startup.

## 1. Check the SSH client

Modern Windows 10/11 PCs commonly have the OpenSSH client available. Check with:

```powershell
ssh -V
```

The client makes outgoing connections. Incoming connections require the OpenSSH Server service (`sshd`). SSH is a separate Windows program that PowerShell can run.

## 2. Install and start the SSH server

Open **PowerShell as administrator** and run:

```powershell
Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
Start-Service sshd
Set-Service -Name sshd -StartupType Automatic
```

If installation reports `RestartNeeded : True`, restart Windows before continuing.

Ensure Windows Firewall allows SSH on TCP port 22:

```powershell
if (Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue) {
    Enable-NetFirewallRule -Name 'OpenSSH-Server-In-TCP'
} else {
    New-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -DisplayName 'OpenSSH Server (sshd)' -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22
}
```

Check the service:

```powershell
Get-Service sshd
```

Its status should be `Running`. Automatic startup keeps the service enabled after a reboot.

Source: [Microsoft OpenSSH installation guide](https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh_install_firstuse).

## 3. Configure the login password

SSH password authentication uses the **Windows account's password**. There is no separate SSH password to configure. A Windows Hello PIN or fingerprint is not that password.

### Use your existing account

If the account already has a password, use it when SSH prompts you.

For an existing local Windows account, open **Settings → Accounts → Sign-in options → Password**, then choose **Add** or **Change**, as available. Changing this password also changes the account's Windows sign-in password.

Microsoft accounts have their own password management. If you use a Microsoft account or passwordless sign-in and want a straightforward separate SSH login, create a local account as below.

### Create a separate local account

In **PowerShell as administrator**, run:

```powershell
net user sshuser * /add
```

Enter and confirm your chosen password at the prompts. Characters remain hidden while you type. The `*` requests an interactive password prompt; it is not the password itself.

This creates a Windows account named `sshuser`. With the default OpenSSH configuration, you can use it for SSH password authentication. Custom account restrictions or authentication settings can affect access.

Sources: [Windows local account passwords](https://support.microsoft.com/en-us/windows/security/change-or-reset-your-local-account-password-in-windows), [Microsoft net user documentation](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/net-user).

## 4. Connect from another machine

On the server PC, find your username and network addresses:

```powershell
$env:USERNAME
ipconfig
```

Look for the **IPv4 Address** under your active Wi-Fi or Ethernet adapter, for example `192.168.1.20`.

On another machine on the same network, run:

```powershell
ssh sshuser@192.168.1.20
```

Replace the example IP with the server PC's address. If using your existing account, replace `sshuser` with that account's username. On first connection, verify the host fingerprint before accepting it, then enter the account password.

After login, commands run on the server PC. Run `exit` to disconnect. The server PC must remain awake and connected to the network.

## 5. Find the public IP and connect over the internet

To display the public IPv4 address used by your connection:

```powershell
Invoke-RestMethod -Uri 'https://api.ipify.org'
```

This contacts [ipify](https://www.ipify.org/). On a home network, the result is usually the router's public IP; with a VPN or proxy, it may be that service's exit IP.

A public IP alone does not make your SSH server reachable. Across different networks, use either:

- A VPN connecting the machines, then connect to the server's VPN address.
- Router port forwarding from an external TCP port to this PC's TCP port 22, plus appropriate firewall rules. This requires an inbound-reachable public IP; carrier-grade NAT can prevent it.

For example, if you configure external port 2222 to forward to the server's port 22:

```powershell
ssh -p 2222 sshuser@YOUR_PUBLIC_IP
```

## 6. Does Windows come with Git?

**A standard Windows 10/11 installation does not include Git by default.** A manufacturer, workplace, or developer setup may have installed it already.

Check in PowerShell:

```powershell
git --version
```

If the command is not recognized, Git may be missing or absent from `PATH`. Install Git for Windows using its [official download page](https://git-scm.com/install/windows), or, if WinGet is available:

```powershell
winget install --id Git.Git -e --source winget
```

Close and reopen PowerShell after installation, then run `git --version` again. Git and OpenSSH are separate tools; installing Git is not required for the Windows SSH server setup above.
