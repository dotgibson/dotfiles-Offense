# The attack box image

One command gives you the whole dotgibson offensive environment on a Mac, a WSL
distro, a Linux laptop or a cloud VM: the zsh/tmux/nvim setup from Core, the
field references, the `htpx` red↔blue corpus, the engagement scope guard and
the `mkreport` pipeline, on Kali.

```sh
docker run --rm -it -v ~/engagements:/home/op/engagements ghcr.io/dotgibson/attackbox:slim
```

## Tags

| Tag | What is in it | Use it for |
| --- | --- | --- |
| `slim` (also `latest`) | Kali + dotfiles-Debian + this repo, wired; pandoc and weasyprint for `mkreport`; openvpn, WireGuard, proxychains, nmap, ncat, socat | A laptop, a jump host, writing the report, getting on the lab VPN |
| `full` | `slim` + `bootstrap.sh --install`: every package in `install/offensive-packages.txt` plus ROADtools | Running an engagement or a lab |
| `slim-vX.Y.Z`, `full-vX.Y.Z` | The image built from that release tag of this repo | Pinning a known-good build |
| `slim-YYYYMMDD`, `full-YYYYMMDD` | Each weekly or release build | Rolling back after a bad Kali week |

Both are built for `linux/amd64` and `linux/arm64`, so Apple Silicon runs them
natively.

## The launcher

`attackbox` wraps the `docker run` flags you would otherwise retype. It runs on
macOS's stock bash 3.2, Linux and WSL, and uses podman when docker is absent.

```sh
# install it straight out of the image
docker run --rm ghcr.io/dotgibson/attackbox:slim \
  cat /opt/dotgibson/dotfiles-Offense/image/attackbox > ~/.local/bin/attackbox
chmod +x ~/.local/bin/attackbox

attackbox                     # shell in the box; a second terminal joins the same tmux session
attackbox --full --vpn        # the full image, with NET_ADMIN + /dev/net/tun for openvpn
attackbox -p 4444 -p 8000     # publish listener ports
attackbox --host-net          # share the host network (Linux; not with --vpn)
attackbox -- nmap -h          # one command, no shell
attackbox status | stop | pull
```

What it mounts:

| Host | In the box | Notes |
| --- | --- | --- |
| `~/engagements` (`ATTACKBOX_DATA`) | `/home/op/engagements` | Read-write. Engagement data never lives in the image |
| `~/.config/attackbox/vpn` (`ATTACKBOX_VPN`) | `/home/op/vpn` | Read-only, only if it exists. Put `.ovpn` and WireGuard configs here |
| volume `attackbox-state` | `/home/op/.local/state` | Shell history survives `--rm` |

Inside, the box is the same shell as a bare-metal box:

```sh
mkengagement acme-ext          # scope-first tree under ~/engagements
scope edit                     # fill IN SCOPE / OUT SCOPE
nmap -sCV 10.10.10.5           # refused unless 10.10.10.5 is in scope
sudo openvpn ~/vpn/lab.ovpn    # needs `attackbox --vpn`
mkreport                       # findings → HTML, PDF, ATT&CK Navigator layer
```

## Distrobox

[distrobox](https://distrobox.it/) shares your host home by default, and links
written there would point into `/opt/dotgibson`, which only exists inside the
container. Give the box its own home, then wire it:

```sh
distrobox create --name attackbox --image ghcr.io/dotgibson/attackbox:slim \
  --home ~/.local/share/attackbox-home
distrobox enter attackbox -- attackbox-wire
distrobox enter attackbox
```

`attackbox-wire` refuses to run against a home that looks like your real one.

## How it is built

`image/Containerfile` stacks the same three layers a real box gets, and calls
each repo's own bootstrap rather than reinstalling anything itself:

```text
kalilinux/kali-rolling               pinned by digest in CI
└─ base    an unprivileged `op` user (uid 1000) with sudo; apt moved to HTTPS
   └─ os   dotfiles-Debian at a release tag: bootstrap.sh --no-upgrade --no-unattended
      └─ slim   this repo: bootstrap.sh, plus image/slim-packages.txt; zsh plugins and
         │      nvim plugins pre-fetched so the first prompt works offline
         └─ full   bootstrap.sh --install
```

Because the image runs the real bootstraps, every image build is also an
end-to-end test of both of them on a clean Kali.

`.github/workflows/image.yml` builds both flavors on native amd64 and arm64
runners, runs `test/check-image.sh` against each, and on a release tag, the
weekly schedule or a manual run, pushes them to GHCR. Each published manifest
is signed with cosign (keyless) and carries SLSA provenance; `slim` also
carries an SBOM (`full`'s is over BuildKit's 80 MiB attestation limit).
Verify before you trust a pull:

```sh
cosign verify ghcr.io/dotgibson/attackbox:slim \
  --certificate-identity-regexp '^https://github.com/dotgibson/dotfiles-Offense/' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
gh attestation verify oci://ghcr.io/dotgibson/attackbox:slim --owner dotgibson
```

## Building it yourself

```sh
make image                 # :slim  → attackbox:slim
make image-full            # :full  → attackbox:full
make image-test            # smoke-test attackbox:slim (FLAVOR=full for the other)
```

Behind a TLS-inspecting proxy, pass its CA bundle: `make image EXTRA_CA=/path/ca.pem`.
The build trusts it and the published image does not (`test/check-image.sh`
checks). Where Kali's mirrors are unreachable, `make image BASE=ubuntu:24.04`
builds the same stages on Ubuntu to test the plumbing; the tools tagged
`# only:kali` are skipped there.

## What the smoke test proves

`test/check-image.sh` runs every check with `--network none`:

- the box runs as `op`, not root, and the login shell is zsh
- an interactive zsh starts with nothing on stderr, so no plugin fetch is left
  for the first prompt
- the offensive stage is linked at band 85 and every role-layer command exists
- this repo's own scope guard and report gates pass inside the image, so the
  runtimes they need are really there
- the real `nmap` in the image refuses an out-of-scope target and refuses when
  no engagement is active
- the build-time CA is gone from the trust store
- on `full`, every tool `offensive.zsh` calls by name is on `PATH`

## Limits

- The box's operator is uid 1000. Rootless podman maps your uid to it (the
  launcher does this); Docker Desktop on macOS and Windows handles ownership
  itself. Rootful docker on Linux with a different uid will warn that
  `~/engagements` may not be writable.
- On Docker Desktop, the default network is NAT'd, like WSL2. Publish the
  listener ports you need with `-p`, or use `--host-net` where it is supported.
- `full` follows Kali rolling. A package Kali drops is reported by the
  bootstrap and skipped, not a failed build; the smoke test fails only on the
  tools the role layer itself calls.
- Authorized engagements only. The image carries the scope guard because the
  tools in it do not ask.
