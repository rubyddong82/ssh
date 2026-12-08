# Windows SSH server setup

Set up a Windows PC so another machine can connect to it over SSH. The script installs OpenSSH Server, configures password authentication, starts `sshd` automatically, and allows TCP port 22 through Windows Firewall. It also prints local connection commands, the public IPv4 address, and the server host key fingerprint.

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

For direct script execution from an already elevated 64-bit Windows PowerShell window, the equivalent command is:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Setup-SshServer.ps1
```

If the account already exists, the script reuses it **without changing its password or permissions**. Enter its existing Windows password when connecting. To change an existing local account's password, use **Settings → Accounts → Sign-in options → Password** on that PC. A Windows Hello PIN is not an SSH password.

## Connect from the other PC

Use one of the printed local addresses, for example:

```powershell
ssh sshuser@192.168.1.20
```

Compare the fingerprint with the server's output before accepting the host key, then enter the account password. Run `exit` to disconnect.

The public IPv4 lookup contacts `https://api.ipify.org` with a 10-second timeout. A failed lookup leaves the SSH setup in place and prints a command to retry it.

For internet access, configure a VPN between the machines or forward a router port to this PC's TCP port 22. For example, if external port 2222 forwards to port 22:

```powershell
ssh -p 2222 sshuser@YOUR_PUBLIC_IP
```

The script configures the Windows firewall; router configuration is a separate step. A VPN/proxy can change the reported public IP, and carrier-grade NAT can prevent inbound forwarding. Keep the server PC awake and connected.

## Repeat runs and existing configurations

- Repeat runs reuse the account and installed feature. If Windows requests a reboot, restart and run the script again.
- Before changing `sshd_config`, the script makes a timestamped backup beside it. It preserves `Match` sections, validates the configuration, and restores the backup if validation or restart fails.
- The script enables global password authentication and expects port 22. Existing per-user, per-group, or per-address restrictions remain in effect. It checks effective password settings for a localhost connection; address-specific rules and organizational policies may still restrict remote access.
- A successful listener check confirms the local service is listening. Test the actual connection from your other machine to verify the complete network path and credentials.
- A failed run may leave an account, installed feature, or service created by an earlier step. Follow the reported error and rerun after correcting it.

For the manual setup steps and Git installation notes, see [windows-ssh-setup.md](windows-ssh-setup.md).

## Read-only checks

To check script syntax, repeatable configuration edits, preservation of `Match` rules, password confirmation, and launcher arguments:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\Test-SetupSsh.ps1
```

These checks mock launcher process creation and never run the installation steps or change accounts, services, or firewall rules. They do not replace testing a real connection after setup.

## References

- [Microsoft OpenSSH installation guide](https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh_install_firstuse)
- [Windows OpenSSH configuration](https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh-server-configuration)
- [Windows local account password management](https://support.microsoft.com/en-us/windows/security/change-or-reset-your-local-account-password-in-windows)
