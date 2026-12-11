# Rex server

On Arch, the installer sets up [Rex](https://www.superlogical.com/rex) from
Superlogical's signed pacman repository and runs a personal Rex server for your
account that starts at boot. Clients reach it over SSH. For exact paths and
installer behavior, use the [configuration](../contracts/configuration.md)
and [installer](../contracts/installer.md) contracts.

## What changes

- **Signing key.** [`rex.asc`](../../linux/arch/rex/rex.asc) is added to
  pacman's keyring and locally signed. The installer pins its fingerprint,
  `E286 36AC 7190 5C6D DE40 C1ED FAA6 B80F 6413 07A7`, and refuses a key file
  that doesn't match.
- **Repository.** [`rex.conf`](../../linux/arch/rex/rex.conf) is installed to
  `/etc/pacman.d/rex.conf`, and `Include = /etc/pacman.d/rex.conf` is appended
  once to `/etc/pacman.conf`. The repository requires signed databases and
  packages.
- **Package.** When `rex` isn't installed, the installer runs
  `sudo pacman -Syu --needed --noconfirm rex`. Arch doesn't support partial
  upgrades, so the first install upgrades the whole system. After that, Rex
  updates arrive with normal system updates.
- **Server.** `rex server install` enables the `rex.socket` user unit and
  lingering for your account. The socket starts at boot and keeps listening
  while you're logged out. The first client connection starts the server.

The installer skips Rex on other platforms and in minimal mode.
`--no-packages` still sets up the key and repository, and enables the server
if `rex` is already installed. Without a systemd user session, such as under
`su` or in a container, it skips the server and asks you to run
`rex server install` after logging in.

## Apply

From the repository root, on the Arch machine:

```bash
./install.sh --dry-run   # lists any Rex steps still to do
./install.sh
```

The key, repository, and package steps ask for a sudo password; a configured
askpass helper shows a GUI prompt. Each step is skipped when it's already done,
so running the installer again changes nothing.

## Verify

```bash
pacman -Q rex
systemctl --user is-enabled rex.socket
loginctl show-user "$USER" --property=Linger
rex server status
./install.sh --doctor
./install.sh --check
```

Expect `enabled` and `Linger=yes`. `rex server status` starts the server if
it isn't running and prints its endpoint. `--doctor` fails when `rex` is
missing or the server doesn't start at boot. `--check` reports a changed
`rex.conf` or a missing `Include` line.

## Connect

From a client whose SSH key this machine accepts:

```bash
ssh USER@HOST rex version
rex -S ssh://USER@HOST ls
```

In Rex for Mac, choose **Add Remote Host…** and enter `ssh://USER@HOST`. The
connection follows sshd's rules, including the
[post-quantum key exchange](ssh-server.md). Rex for iOS can't meet that rule;
see [Rex on iPhone](rex-iphone.md).

## Roll back

```bash
rex server uninstall        # disables rex.socket and stops the server
loginctl disable-linger     # only if no other user service needs lingering
sudo pacman -R rex
sudo rm /etc/pacman.d/rex.conf
sudo sed -i '\|^Include = /etc/pacman.d/rex.conf$|d' /etc/pacman.conf
sudo pacman-key --delete E28636AC71905C6DDE40C1EDFAA6B80F641307A7
```

Stopping the server ends every program running in its sessions. The next full
install sets everything up again, and `--check` reports the repository as
missing.
