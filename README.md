l2tp-ipsec-vpn-client
===
[![](https://images.microbadger.com/badges/image/ubergarm/l2tp-ipsec-vpn-client.svg)](https://microbadger.com/images/ubergarm/l2tp-ipsec-vpn-client) [![](https://images.microbadger.com/badges/version/ubergarm/l2tp-ipsec-vpn-client.svg)](https://microbadger.com/images/ubergarm/l2tp-ipsec-vpn-client) [![License](https://img.shields.io/github/license/mashape/apistatus.svg)](https://github.com/ubergarm/l2tp-ipsec-vpn-client/blob/master/LICENSE)

A tiny Alpine based docker image to quickly setup an L2TP over IPsec VPN client w/ PSK.

## Fork changes

1. libreswan 5.3 on a supported Alpine release. VPN servers that only offer `modp1024` need the older `1.0.0` image, see [Image versions](#image-versions)
2. optional command run shortly after the connection is requested (`VPN_CMD_ON_CONNECTED`)
3. optional connection monitoring that stops the container when the tunnel's local address is gone (`VPN_LOCAL_GATEWAY`)

See [Run](#run) for how to set them.

## Motivation
Does your office or a client have a VPN server already setup and you
just need to connect to it? Do you use Linux and are jealous that the
one thing a MAC can do better is quickly setup this kind of VPN? Then
here is all you need:

1. VPN Server Address
2. Pre Shared Key
3. Username
4. Password

## Run
The container reads these environment variables:

| Variable | Required | What it does | Example | When unset |
| --- | --- | --- | --- | --- |
| `VPN_SERVER_IPV4` | yes | IPv4 address or hostname of the VPN server | `1.2.3.4` | the container exits at startup, naming the variable; the same when empty (rules below) |
| `VPN_PSK` | yes | IPsec pre shared key | `my pre shared key` | the container exits at startup, naming the variable; the same when empty (rules below) |
| `VPN_USERNAME` | yes | L2TP/PPP username | `myuser@myhost.com` | the container exits at startup, naming the variable; the same when empty (rules below) |
| `VPN_PASSWORD` | yes | L2TP/PPP password | `mypass` | the container exits at startup, naming the variable; the same when empty (rules below) |
| `VPN_CMD_ON_CONNECTED` | no | a shell command run once inside the container, once the tunnel is up: checked about 17 seconds after the L2TP connection is requested, then every 5 seconds for up to 60 seconds. If the tunnel does not come up it is not run, and one line on stderr says it was skipped, unless `VPN_LOCAL_GATEWAY` monitoring has already stopped the container | `ip route add 192.168.42.0/24 dev ppp0` | nothing runs |
| `VPN_LOCAL_GATEWAY` | no | the tunnel's local address; the container checks every 45 seconds that an interface carries it and stops itself when it is gone, so Docker or Kubernetes can restart it. Set it to the tunnel's actual local address (read it from `ip a show ppp0` on a working connection): a well-formed address that no interface carries stops a healthy tunnel, one that another interface carries is never seen as gone, and a malformed value turns monitoring off (see below) | `192.168.42.1` | no monitoring; an empty or whitespace-only value counts as unset |

A non-blank `VPN_LOCAL_GATEWAY` that is not a dotted IPv4 address (four octets, 0-255, no leading zeros) does not stop the container: the monitor prints one line to stderr, starting `monitor-vpn.sh: VPN_LOCAL_GATEWAY is not a dotted IPv4 address (four octets, 0-255)`, and exits, and the container keeps running with no monitoring. The monitor is started about 40 seconds after the IPsec connection is up, and only if the L2TP connection request could be written, so the line appears then, not at startup. An empty or whitespace-only value prints nothing. When the monitor stops the container, it first prints one line to stderr, starting `monitor-vpn.sh: stopping xl2tpd`, that says whether the address was on no interface or `ifconfig` failed.

Setup environment variables for your credentials and config:

    export VPN_SERVER_IPV4='1.2.3.4'
    export VPN_PSK='my pre shared key'
    export VPN_USERNAME='myuser@myhost.com'
    export VPN_PASSWORD='mypass'
    # optional: replace the VPN_LOCAL_GATEWAY address with your tunnel's actual local address before uncommenting
    # export VPN_CMD_ON_CONNECTED='ip route add 192.168.42.0/24 dev ppp0'
    # export VPN_LOCAL_GATEWAY='192.168.42.1'

Build the image from the repository root:

    docker build -t l2tp-ipsec-vpn-client .

All four are required. No value may contain a line break. `VPN_PSK` may not
contain both `"` and `'`. Username, password and PSK are at most 255 bytes.
`VPN_SERVER_IPV4` takes an IPv4 address or a hostname (letters, digits, `.`
and `-`) of at most 99 bytes. No dot-separated part may be empty or start or
end with `-`; one trailing `.` is allowed. The container exits at startup if a value breaks
one of these rules, naming the variable but never printing its value.

Now run it (you can daemonize of course after debugging):

    docker run --rm -it --privileged --net=host \
               -v /lib/modules:/lib/modules:ro \
               -e VPN_SERVER_IPV4 \
               -e VPN_PSK \
               -e VPN_USERNAME \
               -e VPN_PASSWORD \
               -e VPN_CMD_ON_CONNECTED \
               -e VPN_LOCAL_GATEWAY \
                  l2tp-ipsec-vpn-client

The upstream `ubergarm/l2tp-ipsec-vpn-client` image does not include the two optional variables, so build locally or use this fork's
[`wolasss/l2tp-ipsec-vpn-client`](https://hub.docker.com/r/wolasss/l2tp-ipsec-vpn-client) image to use them.

## Image versions

| Tag | Alpine | libreswan | Use it when |
| --- | --- | --- | --- |
| `2.x`, `latest` | 3.23 | 5.3 | your VPN server supports `modp2048` or `modp1536` |
| `1.0.0` | 3.11 (no longer supported) | 3.29 | your VPN server only offers `modp1024` (DH group 2), which is weak and missing from Alpine's libreswan 5 |
| `legacy` | - | - | you need the 2020 image that was `latest` before `1.0.0` |

Upgrading from `1.0.0` with your own `/etc/ipsec.conf` mounted: start from this repository's [ipsec.conf](ipsec.conf). An old file fails on libreswan 5 without `ikev1-policy=accept`, or if `ike=` lists `modp1024`.

## Health
The image has a Docker health check, so `docker ps` shows the container as
`starting`, then `healthy` or `unhealthy`:

- With `VPN_LOCAL_GATEWAY` set, healthy means that address is on an interface.
  A value that is not a dotted IPv4 address is always unhealthy.
- Without it, healthy means an interface whose name starts with `ppp` has an
  IPv4 address.

Health is reported only. Docker does not restart or stop an unhealthy
container. Under `--net=host` a PPP link the host itself owns also counts, so
the check without `VPN_LOCAL_GATEWAY` is best effort.

    docker inspect --format '{{.State.Health.Status}}' <container>

A compose service can wait for the tunnel with `depends_on:` and
`condition: service_healthy`.

## Route
From the host machine configure traffic to route through VPN link:

    # confirm the ppp0 link and get the peer e.g. (192.0.2.1) IPV4 address
    ip a show ppp0
    # route traffic for a specific target ip through VPN tunnel address
    sudo ip route add 1.2.3.4 via 192.0.2.1 dev ppp0
    # route all traffice through VPN tunnel address
    sudo ip route add default via 192.0.2.1 dev ppp0
    # or
    sudo route add -net default gw 192.0.2.1 dev ppp0
    # and delete old default routes e.g.
    sudo route del -net default gw 10.0.1.1 dev eth0
    # when your done add your normal routes and delete the VPN routes
    # or just `docker stop` and you'll probably be okay

## Test
You can see if your IP address changes after adding appropriate routes e.g.:

    curl icanhazip.com

## Debugging
The container log shows why a connection failed:

- `NO_PROPOSAL_CHOSEN`: the server accepts none of the offered ciphers. It may only offer `modp1024`, see [Image versions](#image-versions).
- `global ikev1-policy=drop does not allow IKEv1 connections` or `IKE DH algorithm 'modp1024' is not supported`: a mounted `ipsec.conf` still has settings for the old version.
- `No XFRM/NETKEY kernel interface detected` (`1.0.0` and older): try `sudo modprobe af_key` on the host.

## Strongswan
The previous `strongswan` based version of this docker image is still available on docker hub here:
```bash
docker pull ubergarm/l2tp-ipsec-vpn-client:strongswan
```

## Development
Run `./check.sh` from the repository root before sending a change. It runs ShellCheck over every script, checks the Dockerfile and config templates, checks that the IPv4 check copied into `healthcheck.sh` still matches `monitor-vpn.sh`, and runs every test suite (`test-startup.sh` and each `tests/*.test.sh`). It needs `sh` and [ShellCheck](https://www.shellcheck.net/) on `PATH`, and fails if ShellCheck is missing. When `busybox` is on `PATH`, it also runs `test-startup.sh` under `busybox ash`, the shell family the Alpine image ships. Busybox is optional: without it the gate still runs every suite under `sh` and prints a line saying the busybox pass was not run. No network, Docker or root needed.

## Releasing
Push a `vX.Y.Z` tag on an up-to-date `master` to publish `wolasss/l2tp-ipsec-vpn-client` as `X.Y.Z` and `latest`:

    git tag vX.Y.Z
    git push origin vX.Y.Z

A `vX.Y.Z-rc.N` tag publishes only `X.Y.Z-rc.N` and leaves `latest` alone.

One-time setup: create a Docker Hub access token with Read & Write permission and store it as the repository secret `DOCKERHUB_TOKEN`:

    gh secret set DOCKERHUB_TOKEN --repo wolasss/l2tp-ipsec-vpn-client

## TODO
- [x] `ipsec` connection works
- [x] `xl2tpd` ppp0 device creates
- [x] Can forward traffic through tunnel from host
- [x] Pass in credentials as environment variables
- [x] Dynamically template out the default config files with `sed` on start
- [x] Update to use `libreswan` instead of `strongswan`
- [ ] See if this can work without privileged and net=host modes to be more portable

## References
* [royhills/ike-scan](https://github.com/royhills/ike-scan)
* [libreswan reference config](https://libreswan.org/wiki/VPN_server_for_remote_clients_using_IKEv1_with_L2TP)
* [Useful Config Example](https://lists.libreswan.org/pipermail/swan/2016/001921.html)
* [libreswan and Cisco ASA 5500](https://sgros.blogspot.com/2013/08/getting-libreswan-connect-to-cisco-asa.html)
* [NetDev0x12 IPSEC and IKE Tutorial](https://youtu.be/7oldcYljp4U?t=1586)
