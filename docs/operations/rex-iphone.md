# Rex on iPhone

Rex for iOS reaches your personal [Rex server](rex-server.md) over SSH, through
your own WireGuard VPN. The installer doesn't do any of this; these are manual
steps.

## Why a second sshd

Rex for iOS has its own SSH client, and it
[offers only classical key exchange](https://www.superlogical.com/rex/docs/security/post-quantum.md).
The [SSH server](ssh-server.md) setup accepts only post-quantum hybrids, so the
main sshd and the phone have no method in common. sshd can't relax
`KexAlgorithms` for one client, because the setting isn't allowed in `Match`
blocks.

On 2026-12-14, Rex for iOS offered these methods, in this order:

```text
ecdh-sha2-nistp384
ecdh-sha2-nistp256
ecdh-sha2-nistp521
curve25519-sha256
curve25519-sha256@libssh.org
```

Instead, a second sshd, `sshd-vpn`, listens on its own port, accepts classical
key exchange, and admits only addresses in the WireGuard subnet. The phone's
tunnel uses a WireGuard preshared key, which WireGuard provides for
post-quantum resistance, so traffic recorded on the internet stays protected
even though the SSH session inside it is classical. The tunnel ends at the
router, so the last hop across your LAN carries the classical SSH session on
its own. The main sshd stays post-quantum only.

```text
Rex for iOS ── ssh://…:2222 ──▶ WireGuard (preshared key) ──▶ router ── LAN ──▶ sshd-vpn ──▶ Rex server
```

## Values

Replace these placeholders with your own values. On the Arch box, the private
`home-router-ops` skill records them.

| Placeholder | Meaning |
| --- | --- |
| `USER` | Your account on the server |
| `SERVER_LAN_ADDRESS` | The server's fixed LAN address |
| `SERVER_NAME` | The server's name in the router's DNS |
| `LAN_SUBNET` | The home LAN, such as `192.168.1.0/24` |
| `ROUTER_LAN_ADDRESS` | The router's LAN address, which VPN clients use for DNS |
| `VPN_SUBNET` | The WireGuard subnet, such as `10.0.200.0/24` |
| `PHONE_VPN_ADDRESS` | An unused address in `VPN_SUBNET` for the phone |
| `VPN_ENDPOINT` | The router's public `HOST:PORT` for WireGuard |
| `ROUTER_WG_PUBLIC_KEY` | The router's WireGuard public key |
| `WG_INTERFACE` | The router's WireGuard interface name |

## 1. Put the iPhone on WireGuard

Install the WireGuard app from the App Store. Then, on the server, create the
phone's keys and tunnel config in a private directory under the runtime
directory, which lives in memory:

```bash
sudo pacman -S --needed wireguard-tools qrencode
d=$(mktemp -d "$XDG_RUNTIME_DIR/wg-iphone.XXXXXX")
wg genkey > "$d/key"
wg pubkey < "$d/key" > "$d/key.pub"
wg genpsk > "$d/psk"
cat > "$d/iphone.conf" <<EOF
[Interface]
PrivateKey = $(cat "$d/key")
Address = PHONE_VPN_ADDRESS/32
DNS = ROUTER_LAN_ADDRESS

[Peer]
PublicKey = ROUTER_WG_PUBLIC_KEY
PresharedKey = $(cat "$d/psk")
Endpoint = VPN_ENDPOINT
AllowedIPs = LAN_SUBNET, VPN_SUBNET
PersistentKeepalive = 25
EOF
cat "$d/key.pub" "$d/psk"
```

Add the phone as a peer on the router with the printed public key and
preshared key. On RouterOS 7:

```text
/interface/wireguard/peers/add interface=WG_INTERFACE allowed-address=PHONE_VPN_ADDRESS/32 public-key="PHONE_PUBLIC_KEY" preshared-key="PRESHARED_KEY" comment="iPhone"
```

Show the config as a QR code. In the WireGuard app, tap **+**, choose
**Create from QR code**, and scan it. Then delete the files, so that only the
phone and the router hold the keys:

```bash
qrencode -t ansiutf8 < "$d/iphone.conf"
rm -r "$d"
```

Test the tunnel on mobile data rather than home Wi-Fi, because a test from
inside the LAN can mislead. The app shows a **Latest handshake** time once the
tunnel is up, and the router's peer shows a recent `last-handshake`.

## 2. Add the VPN-only sshd

Create `/etc/ssh/sshd_config_vpn`:

```bash
sudo tee /etc/ssh/sshd_config_vpn >/dev/null <<'EOF'
# sshd for WireGuard peers only, for clients without post-quantum key
# exchange such as Rex for iOS. The tunnel's preshared key keeps the path
# post-quantum. Deliberately no Include of sshd_config.d: 05-pq-kex.conf
# would win, and AllowUsers lines add up, so the main AllowUsers would admit
# every address.
Port 2222
ListenAddress SERVER_LAN_ADDRESS
PidFile /run/sshd-vpn.pid

KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512,curve25519-sha256

PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
AuthenticationMethods publickey
PermitEmptyPasswords no
PermitRootLogin no
AllowUsers USER@VPN_SUBNET

X11Forwarding no
AllowAgentForwarding no
ClientAliveInterval 300
ClientAliveCountMax 2
LogLevel VERBOSE

AuthorizedKeysFile .ssh/authorized_keys
Subsystem sftp /usr/lib/ssh/sftp-server
EOF
```

SSH uses the first method in the client's list that the server also accepts, so
the order here doesn't matter. The phone gets `curve25519-sha256`, its only
match. A current OpenSSH client prefers a post-quantum method and still gets
one. Leave TCP and Unix-socket forwarding at their defaults, which allow them.

Create `/etc/systemd/system/sshd-vpn.service`, modelled on Arch's
`sshd.service`:

```bash
sudo tee /etc/systemd/system/sshd-vpn.service >/dev/null <<'EOF'
[Unit]
Description=OpenSSH Daemon for WireGuard peers
After=network.target sshdgenkeys.service
Wants=sshdgenkeys.service

[Service]
Type=notify-reload
ExecStart=/usr/bin/sshd -D -f /etc/ssh/sshd_config_vpn
KillMode=process
Restart=always

[Install]
WantedBy=multi-user.target
EOF
sudo sshd -t -f /etc/ssh/sshd_config_vpn
sudo systemctl daemon-reload
sudo systemctl enable --now sshd-vpn
```

`sshd -t` prints nothing when the config is valid. The second daemon uses the
same host keys as the main one.

## 3. Authorize the phone's SSH key

Install Rex from the App Store; it needs iOS 26 or later. In
**Settings > SSH Key**, create a key or import one. A key kept in the Secure
Enclave is always ECDSA P-256, which sshd accepts. Superlogical's docs don't
describe exporting the public key, so use the key's copy or share action and
get the public key to the server.

On the server, add it with a `from=` option, so that the key works only from
the phone's VPN address, on either sshd:

```bash
echo 'from="PHONE_VPN_ADDRESS" ecdsa-sha2-nistp256 AAAA... rex-iphone' >> ~/.ssh/authorized_keys
```

## 4. Add the server in Rex for iOS

Turn the WireGuard tunnel on. `sshd-vpn` admits only `VPN_SUBNET`, so keep the
tunnel on at home too. iOS runs one VPN at a time, so leave Rex's built-in
Tailscale off; turning it on disconnects WireGuard.

In **Settings > Remote Hosts**, add:

```text
ssh://USER@SERVER_NAME:2222
```

If the name doesn't resolve, use `SERVER_LAN_ADDRESS`. On the first
connection, compare the host key fingerprint that Rex shows with the server's:

```bash
for k in /etc/ssh/ssh_host_{ed25519,ecdsa}_key.pub; do ssh-keygen -lf "$k"; done
```

Create a session on the phone; `rex ls` on the server then lists it.

## Verify

```bash
systemctl is-active sshd-vpn
sudo ss -tlnp 'sport = :2222'
sudo sshd -T | grep -i '^kexalgorithms'
ssh -p 2222 USER@SERVER_LAN_ADDRESS true
journalctl -u sshd-vpn -n 20
```

Expect `active`, and sshd listening on `SERVER_LAN_ADDRESS:2222`. The main
sshd should still list only the post-quantum methods. The `ssh` attempt from
the LAN should fail, and the journal should show
`not listed in AllowUsers`. After the phone connects, the journal shows
`Accepted publickey for USER from PHONE_VPN_ADDRESS`.

If Rex reports no key exchange in common, the phone and the sshd it reached
share no method. Rex hangs up by itself, so the journal shows only
`Connection closed by PHONE_VPN_ADDRESS … [preauth]`, without the methods the
phone offered. Check that the host in Rex uses port 2222, because the main sshd
on port 22 always fails this way. If the port is right, compare `KexAlgorithms`
with the list in [Why a second sshd](#why-a-second-sshd).

## Roll back

```bash
sudo systemctl disable --now sshd-vpn
sudo rm /etc/systemd/system/sshd-vpn.service /etc/ssh/sshd_config_vpn
sudo systemctl daemon-reload
sed -i '/ rex-iphone$/d' ~/.ssh/authorized_keys
```

On the router, remove the peer with
`/interface/wireguard/peers/remove [find comment="iPhone"]`, and delete the
tunnel in the WireGuard app.

## Why not a plain HTTP listener

Rex can serve its API over plain HTTP for a VPN, with
`--extra-listen http://ADDRESS:7297 --allow-anonymous`
([remote access](https://www.superlogical.com/rex/docs/linux/remote-access.md)).
That's a poor fit here:

- It has no authentication. Every connection gets full access, which means a
  shell as you.
- WireGuard ends at the router, not the server, so the listener would sit on
  the LAN address, where every device on the LAN could reach it.
- The hop from the router to the server would be unencrypted.
- Superlogical's docs don't say whether Rex for iOS accepts `http://` hosts.
