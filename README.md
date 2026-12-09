# Windows SSH server setup

Set up a Windows PC so another machine can connect to it over SSH. The script installs OpenSSH Server, configures password authentication, starts `sshd` automatically, and allows the selected TCP port through Windows Firewall. It also prints local connection commands, the public IPv4 address, and the server host key fingerprint.

## Run on the PC you want to access

Clone this repository, then run the launcher from PowerShell:

```powershell
git clone https://github.com/rubyddong82/ssh.git
cd ssh
.\Setup-SshServer.cmd
```

If Git is missing, install [Git for Windows](https://git-scm.com/install/windows) first, or download this repository as a ZIP and extract it. The commands above assume you are running from the directory where you want the clone.

You can also **double-click `Setup-SshServer.cmd`** in File Explorer. Accept the Windows administrator prompt. The launcher opens a 64-bit Windows PowerShell window and supplies the necessary flags; that window stays open so you can read the public IP and connection commands.

The launcher uses `-ExecutionPolicy Bypass` for the launched PowerShell processes. It does not change the machine's persistent execution policy. Organizational policies may still prevent scripts or feature installation.

The default account is `sshuser`. If it does not exist, the script asks you to enter and confirm a nonempty password at hidden prompts. Windows password policy also applies. The account is added to the standard Users group.

To choose another local account name:

```powershell
.\Setup-SshServer.cmd tony
```

Names must start with a letter and use up to 20 letters, digits, underscores, or hyphens. They are normalized to lowercase.

The default port is **22**. If port 22 cannot be bound, the script tries **2222**, including when WSL mirrored networking already uses port 22. It prints the selected port and updates the firewall and connection commands. Existing servers are reused without contacting Windows Update again.

The SSH firewall rule applies to Domain, Private and Public network profiles, including home Wi-Fi that Windows has classified as Public. Stop and Cleanup disable or remove this same rule.

To explicitly choose a username and port:

```powershell
.\Setup-SshServer.cmd sshuser 2222
```

An explicitly requested occupied port produces an error. The setup configures and validates the port before starting the service, so a port conflict cannot prevent it from applying the new port.

For direct script execution from an already elevated 64-bit Windows PowerShell window, the equivalent command is:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Setup-SshServer.ps1
```

If the account already exists, the script reuses it **without changing its password or permissions**. Enter its existing Windows password when connecting. To change an existing local account's password, use **Settings → Accounts → Sign-in options → Password** on that PC. A Windows Hello PIN is not an SSH password.

New SSH sessions open **PowerShell 7 (`pwsh`)** when an installed executable is available, with **Windows PowerShell 5.1** as the fallback. Commands such as `ls` work directly. An existing Command Prompt session keeps its shell until you exit and reconnect.

Setup sets `HKLM\SOFTWARE\OpenSSH\DefaultShell` to the full executable path. For Microsoft Store/MSIX installations, it uses the actual packaged executable rather than an alias inside the installing user's profile. Re-run setup after a package update if its versioned executable path changes. Stop and Cleanup keep this shell preference along with the server configuration.

## Turn SSH off or remove it

Run these locally on the Windows PC, or double-click their `.cmd` files. Each launcher requests administrator access and keeps its output window open.

| Command | Result | Account and password |
| --- | --- | --- |
| `.\Stop-SshServer.cmd` | Stops `sshd`, disables startup, and disables the standard SSH firewall rule. | Kept for reuse. |
| `.\Cleanup-SshServer.cmd` | Stops SSH, uninstalls the server feature, removes the standard firewall rule, and deletes tracked setup-created accounts. | Tracked accounts and their login credentials are removed. |
| `.\Setup-SshServer.cmd` | Installs/enables the server again. | Reuses an existing account's password, or prompts for a new one when the account is absent. |

Setup records each newly created account's name and Windows SID in the administrator-protected registry at `HKLM\SOFTWARE\rubyddong82\WindowsSshSetup\Accounts`. Cleanup uses the SID to avoid deleting a replacement account with the same name. Pre-existing accounts, renamed accounts, and the account running cleanup are kept. Their passwords are not changed.

**If you ran an earlier version before account tracking was added**, explicitly name its account when cleaning up:

```powershell
.\Cleanup-SshServer.cmd sshuser
```

Replace `sshuser` if you chose another name. This opts that account into cleanup only if its description is still the earlier script's `SSH login account` marker and it is not the account running cleanup. Other untracked accounts are kept.

Cleanup keeps the SSH client, server configuration/host keys and configuration backups in `%ProgramData%\ssh`, user profile files, and diagnostic logs. Passwords are never stored in script files, registry tracking, or logs. Deleting a setup-created Windows account removes that account's password-based login; cleanup does not blank the password of an account you keep. Router port forwarding must be removed separately.

## Logs and slow Windows installation

OpenSSH itself is a small component. Its Windows Feature on Demand installation can wait on Windows servicing, Windows Update, network access, or update policies; the elapsed time is not a download-size indicator. See [Microsoft's installation troubleshooting](https://learn.microsoft.com/en-us/troubleshoot/windows-server/system-management-components/cant-install-openssh-features).

The scripts display their current step and create a transcript in:

```text
%ProgramData%\rubyddong82\WindowsSshSetup\Logs
```

The exact log filename is printed at startup. While checking, installing or removing the feature, the script prints an elapsed-time update every 10 seconds and any changed latest entry from the system DISM and CBS logs. A job that has not returned is not evidence of installation progress. Password prompts are hidden; typed passwords are not logged.

Each servicing call has a **10-minute script wait limit**. If exceeded, the script prints recent DISM and CBS entries and reports the operation's result as unknown. It does **not** terminate Windows servicing, claim that installation failed or completed, or launch another attempt. Its background job can still be running. If the operation remains stuck, save work and restart Windows normally before retrying.

For a stalled existing run, open a separate terminal in this repository and run:

```powershell
.\Diagnose-SshServer.cmd
```

This saves Windows build details, service/process status, pending-restart markers, relevant update policies and recent DISM/CBS logs. It starts no capability query, installation, removal or repair, so it can collect evidence while servicing is blocked. The diagnostic transcript path is printed at startup. `Internal_Finalize` alone is not an installation result or an error code; the CBS entries can provide the missing context. Update policies and log excerpts may include internal server names or paths, so review them before sharing publicly.

To watch Windows' full servicing log in another PowerShell window:

```powershell
Get-Content "$env:WINDIR\Logs\DISM\dism.log" -Tail 30 -Wait
```

Press **Ctrl+C in that log-viewing window** to stop following the log. If text is selected in a classic console window, press **Esc** to resume console output. Avoid launching a second setup or cleanup while an installation is still running. Updating the repository does not change a copy already running; it gets the new logging on its next launch.

## Connect from the other PC

Use one of the printed local addresses, for example:

```powershell
ssh sshuser@192.168.1.20
```

If the selected port is 2222, use:

```powershell
ssh -p 2222 sshuser@192.168.1.20
```

Compare the fingerprint with the server's output before accepting the host key, then enter the account password. Run `exit` to disconnect.

The public IPv4 lookup contacts `https://api.ipify.org` with a 10-second timeout. A failed lookup leaves the SSH setup in place and prints a command to retry it.

For internet access, configure a VPN between the machines or forward a router port to this PC's selected SSH port. For example, if external port 2222 forwards to the selected internal port:

```powershell
ssh -p 2222 sshuser@YOUR_PUBLIC_IP
```

The script configures the Windows firewall; router configuration is a separate step. A VPN/proxy can change the reported public IP, and carrier-grade NAT can prevent inbound forwarding. Keep the server PC awake and connected.

## Repeat runs and existing configurations

- Repeat runs reuse the account and installed feature. If Windows requests a reboot, restart and run the script again.
- Before changing `sshd_config`, the script makes a timestamped backup beside it. It preserves `Match` sections, validates the configuration, and restores the backup if validation or restart fails.
- The script enables global password authentication and sets the selected port. Existing per-user, per-group, or per-address restrictions remain in effect. It tries to check effective password settings for a localhost connection. If Windows reports `ga_init, unable to resolve user` during this check despite the local account existing, it warns and validates global settings instead. Actual password login and any `Match` rules still need a connection test; address-specific rules and organizational policies may restrict remote access.
- A successful listener check confirms the local service is listening. Test the actual connection from your other machine to verify the complete network path and credentials.
- A failed run may leave an account, installed feature, or service created by an earlier step. Follow the reported error and rerun after correcting it.

For the manual setup steps and Git installation notes, see [windows-ssh-setup.md](windows-ssh-setup.md).

## Read-only checks

To check script syntax, repeatable configuration edits, preservation of `Match` rules, password confirmation, and launcher arguments:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\Test-SetupSsh.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\Test-LifecycleSsh.ps1
```

These checks mock process creation, Windows servicing, account deletion, registry tracking, services and firewall commands. They do not change your PC's SSH setup or replace testing a real connection after setup.

## References

- [Microsoft OpenSSH installation guide](https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh_install_firstuse)
- [Windows OpenSSH configuration](https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh-server-configuration)
- [Windows local account password management](https://support.microsoft.com/en-us/windows/security/change-or-reset-your-local-account-password-in-windows)
