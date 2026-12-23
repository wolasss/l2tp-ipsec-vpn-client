# L2TP over IPsec VPN client

A small Alpine-based VPN client for L2TP/IPsec servers that use a pre-shared key. Pass the server address, key, username and password as environment variables, and the container brings up a `ppp` interface.

Source, issues and full documentation: [github.com/wolasss/l2tp-ipsec-vpn-client](https://github.com/wolasss/l2tp-ipsec-vpn-client)

Fork of `ubergarm/l2tp-ipsec-vpn-client`. It adds:

- a command to run once the tunnel is up
- monitoring that stops the container when the tunnel is lost, so Docker or Kubernetes can restart it
- a Docker health check
- validation of the settings at startup

## Tags

| Tag | Alpine | libreswan | Use it when |
| --- | --- | --- | --- |
| `latest`, `1.0.0` | 3.11 (end of life) | 3.29 | you want the current stable release, or your server only offers `modp1024` (DH group 2) |
| `2.0.0-rc.0` | 3.23 | 5.3 | you want to test the next release, and your server supports `modp2048` or `modp1536` |
| `legacy` | - | - | you need the 2020 image that was `latest` before `1.0.0` |

All images are `linux/amd64`.

**Pin a version.** `latest` will move to `2.x`, which does not support `modp1024`. If your server only offers that group, stay on `1.0.0`.

## Quick start

```bash
export VPN_SERVER_IPV4='1.2.3.4'
export VPN_PSK='my pre shared key'
export VPN_USERNAME='myuser@myhost.com'
export VPN_PASSWORD='mypass'

docker run -d --name vpn --restart unless-stopped \
  --privileged --net=host \
  -v /lib/modules:/lib/modules:ro \
  -e VPN_SERVER_IPV4 \
  -e VPN_PSK \
  -e VPN_USERNAME \
  -e VPN_PASSWORD \
  wolasss/l2tp-ipsec-vpn-client:1.0.0
```

The container needs `--privileged` and `--net=host`. The `ppp` interface appears on the host.

Check the connection:

```bash
docker logs vpn
ip a show ppp0
```

## Docker Compose

```yaml
services:
  vpn:
    image: wolasss/l2tp-ipsec-vpn-client:1.0.0
    restart: unless-stopped
    privileged: true
    network_mode: host
    volumes:
      - /lib/modules:/lib/modules:ro
    environment:
      VPN_SERVER_IPV4: ${VPN_SERVER_IPV4}
      VPN_PSK: ${VPN_PSK}
      VPN_USERNAME: ${VPN_USERNAME}
      VPN_PASSWORD: ${VPN_PASSWORD}
      # Optional:
      # VPN_CMD_ON_CONNECTED: ip route add 192.168.42.0/24 dev ppp0
      # VPN_LOCAL_GATEWAY: 192.168.42.1
```

## Environment variables

| Variable | Required | Description |
| --- | --- | --- |
| `VPN_SERVER_IPV4` | yes | IPv4 address or hostname of the VPN server |
| `VPN_PSK` | yes | IPsec pre-shared key. Cannot contain both `"` and `'` |
| `VPN_USERNAME` | yes | L2TP/PPP username |
| `VPN_PASSWORD` | yes | L2TP/PPP password |
| `VPN_CMD_ON_CONNECTED` | no | Shell command run once inside the container when the tunnel is up. Skipped if the tunnel does not come up |
| `VPN_LOCAL_GATEWAY` | no | The tunnel's **local** IPv4 address. Checked every 45 seconds; the container stops when no interface has it |

If a required variable is missing or invalid, the container exits and logs the variable's name, never its value.

### Run a command after connecting

For example, route a remote network through the tunnel:

```bash
export VPN_CMD_ON_CONNECTED='ip route add 192.168.42.0/24 dev ppp0'
```

Add `-e VPN_CMD_ON_CONNECTED` to `docker run`.

### Reconnect when the tunnel drops

```bash
export VPN_LOCAL_GATEWAY='192.168.42.1'
```

Add `-e VPN_LOCAL_GATEWAY` to `docker run`, and keep a restart policy such as `--restart unless-stopped`.

Despite its name, this must be the tunnel's own local address, not the remote gateway. Read it from `ip a show ppp0` on a working connection. A wrong address stops a healthy tunnel. Do not use this if your server assigns a different address on each connection.

## Health check

`docker ps` shows the container as `healthy` when the tunnel is up:

- with `VPN_LOCAL_GATEWAY`: that address is on an interface
- without it: any `ppp` interface has an IPv4 address

Docker does not restart unhealthy containers by itself. Use `VPN_LOCAL_GATEWAY` for that.

## Troubleshooting

- **`NO_PROPOSAL_CHOSEN`**: the server accepts none of the offered ciphers. On `2.x`, it may only offer `modp1024`; try `1.0.0`.
- **`No XFRM/NETKEY kernel interface detected`** (`1.0.0` and older): run `sudo modprobe af_key` on the host.
- **Upgrading to `2.x` with your own `/etc/ipsec.conf`**: start from the [new default](https://github.com/wolasss/l2tp-ipsec-vpn-client/blob/v2.0.0-rc.0/ipsec.conf). Old files fail without `ikev1-policy=accept`, or if `ike=` lists `modp1024`.

## License

[MIT](https://github.com/wolasss/l2tp-ipsec-vpn-client/blob/master/LICENSE)
