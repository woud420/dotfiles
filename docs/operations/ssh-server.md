# SSH server

On Arch, the installer restricts sshd to post-quantum hybrid key exchange.
This guide covers checking clients, applying the change, verifying it, and
rolling it back. Login hardening, such as keys-only access and allowed users,
stays machine-local. For exact paths and installer behavior, use the
[configuration](../contracts/configuration.md) and
[installer](../contracts/installer.md) contracts.

## What changes

[`05-pq-kex.conf`](../../linux/arch/sshd/05-pq-kex.conf) is installed to
`/etc/ssh/sshd_config.d/05-pq-kex.conf`. It allows only
`mlkem768x25519-sha256`, `sntrup761x25519-sha512`, and its
`sntrup761x25519-sha512@openssh.com` alias. Each one combines a post-quantum
method with X25519, so traffic recorded today can't be decrypted later by a
quantum computer.

The installer skips this file on other platforms, in minimal mode, when sshd is
missing, and when OpenSSH doesn't know `mlkem768x25519-sha256` (before 9.9).

## Check clients first

Clients without one of these methods can't connect. That includes OpenSSH
before 8.5 and some older libssh, PuTTY, and mobile clients. On each OpenSSH
client you use:

```bash
ssh -Q kex | grep -E '^(mlkem768x25519-sha256|sntrup761x25519-sha512)'
```

No output means that client will be refused. For other clients, check their
documentation or test against the server after applying the change.

## Apply

From the repository root, on the Arch machine:

```bash
./install.sh --dry-run   # lists the planned 05-pq-kex.conf install
./install.sh
```

The installer asks for a sudo password; a configured askpass helper shows a
GUI prompt. It backs up any existing copy, writes the file, and runs
`sshd -t`. If sshd rejects the config, the installer deletes the file and
reports an error. Otherwise it reloads sshd, and open sessions stay connected.

## Verify

```bash
sudo sshd -T | grep -i '^kexalgorithms'
ssh -o BatchMode=yes -v localhost exit 2>&1 | grep 'kex: algorithm'
ssh -o BatchMode=yes -o KexAlgorithms=curve25519-sha256 localhost exit
./install.sh --check
```

The first command should list only the three hybrid methods. The second should
show `mlkem768x25519-sha256`. The third should fail with
`no matching key exchange method found`. `sshd -T` shows the effective
value: sshd keeps the first `KexAlgorithms` it reads, so a drop-in that sorts
before `05-` overrides this one, and `--check` does not report that.

## Roll back or allow a legacy client

```bash
sudo rm /etc/ssh/sshd_config.d/05-pq-kex.conf
sudo systemctl reload sshd
```

The next full install puts the file back, and `--check` reports it as missing.
To allow a client without a hybrid method, add a drop-in that sorts first, such
as `01-kex-legacy.conf`, with a wider `KexAlgorithms` list. sshd doesn't allow
`KexAlgorithms` inside `Match` blocks, so that exception applies to every
client of the server.
