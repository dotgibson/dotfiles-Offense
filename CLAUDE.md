# CLAUDE.md — dotfiles-Offense

Project memory for Claude Code, auto-loaded every session. The rules every dotgibson
repo shares (the system and its layers, `core/` being read-only, the `make` vocabulary,
no tooling attribution, commit conventions) are vendored from Core and pulled in here:

@core/CLAUDE.fleet.md

This file says only what is true of this repo. For the Core rules that are not fleet-wide
(the load order, the manifest contract) see dotfiles-core's
[`README.md`](https://github.com/dotgibson/dotfiles-core/blob/main/README.md) and
[`CONTRIBUTING.md`](https://github.com/dotgibson/dotfiles-core/blob/main/CONTRIBUTING.md).

## What this repo is

`dotfiles-Offense` is the **offensive (red) Role layer** of a **twelve-repo dotfiles
system** built on a three-layer model (Core → OS-native → Role). It is the mirror of
`dotfiles-Defense`: engagement scaffolding and attacker tooling, stacked on whatever
OS-native layer the box already runs.

It used to be both layers at once — the OS-native layer for Kali *and* the offensive
role on top. That fusion was defensible while Kali was the fleet's only Debian-family
target; `dotfiles-Debian` now covers the family properly and accepts `ID=kali` as a
first-class target, so the OS half moved there: the apt base list, the SHA-pinned
out-of-band installs, the WSL bootstrap, and the zsh/git/ssh overlays.

**This repo is distro-agnostic and installs nothing by default.** `./bootstrap.sh`
wires symlinks and reports which offensive tools the box has; `--install` is the
opt-in.

## The rule that bites

`core/` is vendored Core and read-only here: fix it upstream (see the fleet rules above).

It arrives here **by fan-out only**: a dotfiles-core release opens a `core.lock`-bump PR
in this repo automatically. There is no local pull any more — `make core-sync` reports
how far behind you are and writes nothing (dotfiles-core#676: a vendored `core/` is a
filtered subset of upstream, which `git subtree pull` cannot produce). It is also no
longer a whole copy of that repo: it carries `core.manifest` + `core.vendor`, so the
authoring tooling (`scripts/audit-core.sh`, `test-core.sh`, `CHANGELOG.md`, `assets/`)
is not here. `offensive/companion` still pulls — see below; that asymmetry is deliberate.

Three things that actually bite on this repo:

- The zsh loader adds an **`offensive` stage** (`… os offensive local`) on top of
  the Core order — band 85, linked as `85-offensive.zsh`. Keep offensive config in
  that layer, not in `core/`.
- **Don't reintroduce an OS layer here.** There is no `os/` directory any more. A
  package manager, a clipboard backend, a path prepend or an `ID=` gate is a sign the
  change belongs in `dotfiles-Debian`, which covers Kali.
- **The three role destinations are Core's to decide, not this repo's.**
  `blib_link_role_layer` (v4.13.1+) links `offensive/offensive.zsh` → band 85,
  `offensive/offensive.conf` → `$CONFIG/tmux/role.conf`, and `offensive/templates/` →
  `$CONFIG/offensive/templates`. Don't hand-roll them again — the block this replaced
  had already drifted from Defense's copy of the same three links. `role.conf` is
  sourced **last** by Core's `tmux.conf`, which is why the `prefix + e` binding lives
  there rather than in an OS overlay: anything sourced earlier can have its key taken
  back by a later `bind`.
- **`--install` has two routes and a third category, and they are not equivalent.** On
  Kali it apt-installs `install/offensive-packages.txt`. On any other Debian-family box it
  installs a small **portable subset** via pipx and go — and pipx's names differ from
  Kali's (`secretsdump.py` not `impacket-secretsdump`, `certipy` not `certipy-ad`), so
  those `HAVE_*` flags will not fire there. The bootstrap's probe knows both names; the
  shell layer does not, yet.
  **The third category runs on BOTH routes**: `_install_apt_absent` (`bootstrap.sh`)
  pipx-installs ROADtools (`roadrecon`, `roadtx`) on Kali too, because apt cannot supply
  it anywhere — so `--install` on Kali is *not* apt-only, which is what this bullet used
  to imply. `install/offensive-packages.txt` says the same thing more bluntly: ROADtools
  is "the ONE upstream tool this file names that `--install` REALLY INSTALLS".

**WSL2 is NAT'd** — a listener/reverse shell isn't LAN-reachable until mirrored
networking is enabled in the *Windows-side* `%UserProfile%\.wslconfig`
(`networkingMode=mirrored`), **not** `/etc/wsl.conf`. That still bites operationally,
but the WSL config itself now lives in `dotfiles-Debian/wsl/`.

Keep all engagement data in `~/engagements` (outside the repo); the repo ships a
paranoid `.gitignore` as backup.

## Where things are

- `offensive/` — engagement scaffolding (the role layer)
- `offensive/hacktheplanet` — CTF/HTB/engagement command cheatsheet (field reference under `OFFENSIVE-METHODOLOGY.md`); folds by section in vim, symlinked to `~/hacktheplanet`, opened with `htp`
- `offensive/exploitdev` — binary-exploitation companion (stack/SEH overflows, egghunters, shellcode, DEP/ASLR, PE backdooring, plus a vulnserver command→bug→technique map as the practice target); same vim-fold UX, symlinked to `~/exploitdev`, opened with `xdev`
- `offensive/evasion` — defense-evasion companion (AV/AMSI/AppLocker bypass, client-side macro access, process injection, egress/C2, advanced AD); symlinked to `~/evasion`, opened with `evade`
- `offensive/ippsec` — **the method**: workflow habits + signature moves from IppSec's HTB catalog (the "always be running recon" loop, shell stabilization, the scripted `cmd.Cmd` pseudo-shell, the unsticking playbook) — the altitude *above* the command refs; same vim-fold UX, symlinked to `~/ippsec`, opened with `ipp`. Reusable starting points in `offensive/templates/`: `pseudo-shell.py`, plus `engagement.md`/`finding.md`/`writeup.md` scaffolds. Helpers in `offensive/offensive.zsh`: `mkengagement` (dated engagement tree), `eng` (fzf engagement switcher — the shell twin of the `prefix+e` tmux popup), `bhce` (NetExec → BloodHound CE), `nmapsweep`, `ttyup`, `note`, `logshell` (`script(1)` audit-trail recorder), `lhost`, `hethttp` (quick delivery web server on `0.0.0.0`, advertises the reachable callback URL via `lhost`), `cde`, `rocks`, `redup` (manual, opt-in refresh of the fast-moving offensive tools — nuclei/katana/searchsploit; attacker box only, never mid-engagement), `c2up`/`c2down` (the **C2 quick-start pack** below), plus the **lab-in-a-box** helpers (below)
- `offensive/activedirectory` — the **AD & Entra ID attack-path field reference** (`ad`): ADCS ESC1–16, Kerberos/roasting/delegation (constrained, RBCD), ACL/DACL abuse, Shadow Credentials, NTLM relay + coercion, on-host credential access/DCSync, lateral/tickets, domain/forest trusts, and the Entra/M365 tenant layer (device-code, PRT/token abuse, ROADtools). Same vim-fold UX, symlinked to `~/ad`. The flat superset that gathers the AD slice the per-service `hacktheplanet` and the paired-detection `companion` (`htpx`) cover piecemeal; the blue mirror is `PURPLE-TEAM.md`
- **C2 quick-start pack** — `offensive/c2` is the sixth vim-folded field reference (`c2`, symlinked `~/c2`): channel choice (HTTPS/mTLS/SMB-P2P/tunnel), per-framework quick-starts for **Sliver** and **AdaptixC2**, listener-profile OPSEC, and the blue mirror cross-linked to the companion pairs. Listener-profile starting points live in `offensive/templates/c2/` (`sliver-listeners.sliver`, `adaptix-profile.json`, `adaptix-listener-{http,smb}.json`). The helpers are `c2up [sliver|adaptix]` / `c2down [sliver|adaptix|all]` in `offensive/offensive.zsh`: stand a team server up/down **inside the active engagement** (logged, PID-file, seeds the profiles from `templates/c2/`), guarded by `HAVE_SLIVERSRV`/`HAVE_ADAPTIX`. NOT scope-guarded — a listener binds an interface, it takes no target. The AdaptixC2 SMB named-pipe beacon is the channel the purple-loop proves end-to-end (htpx `adaptix-smb-beacon` ↔ `smb-beacon-namedpipe`)
- `offensive/cloud` — the **cloud attack-path field reference** (`cloud`, symlinked `~/cloud`), the seventh vim-folded ref: AWS IAM privilege-escalation paths (self-grant / PassRole / AssumeRole) + Pacu, the AWS compute/secrets/IMDS/CloudTrail-blinding plane, and the Azure/Entra token world (device-code, refresh tokens, PRT) + **AzureHound** + the ARM resource plane (run-command, Key Vault, storage, automation, managed identity). Hand-authored like `ad` (not part of the vendored companion tree); cross-links the htpx cloud pairs in `«guillemets»` and the "detection is the use, not the mint" truths. Its tooling (pacu, azurehound, roadtools) is documented, not probed — so nothing new lands in `install/tools.lst`
- **lab-in-a-box** (`offensive/offensive.zsh`): the practice-box twin of the engagement scaffolding, for daily HTB/PG/CTF and OSCP/CPTS/CRTO prep. `mklab <box> [target] [platform]` creates a workspace under `$LABS_DIR` (default `~/labs`, kept separate from `$ENGAGEMENTS_DIR` so client data and practice never share a tree) and **seeds the single target into `scope/scope.txt`** so the scope guard passes it with no edit while still failing closed for anything else; it also seeds a cert-tagged `writeup.md` from `offensive/templates/writeup.md`. `labs` is the fzf switcher (twin of `eng`). `vpnup [profile]`/`vpndown` bring the HTB/PG OpenVPN tunnel up (reading `$ATTACKBOX_VPN`, the same dir the attack box mounts) and down. `labbox` is a thin wrapper over the `attackbox` launcher pointed at `$LABS_DIR` with `--vpn` and its own container name, so a lab box and a client box run side by side. All of it rides the existing `$ENGAGEMENT` machinery — scope guard, `note`, `nmapsweep`, `mkreport` just work
- `offensive/operator/` — the **operator MCP server** (`operator-mcp.py`): exposes the
  engagement toolkit to an MCP client (Claude Code) over stdio — the agent-facing twin of
  the `offensive.zsh` helpers, riding the SAME guards. Seven tools: `htpx_search`/`htpx_get`
  (read-only corpus), `scope_show`/`scope_test` (classify targets, resolving no DNS),
  `engagement_status`, `note` (append-only to `$ENGAGEMENT/notes.md`) and `recon`. `recon`
  runs a tool off a fixed allowlist — exactly the set `offensive/scopeguard/` wraps — **only
  after** `scope-guard.py check` clears every target in its argv, and takes an argv LIST, not
  a shell string: there is no arbitrary-command tool, by design. **Fails closed** — no active
  engagement disables `note`/`recon`. Stdlib-only (hand-rolled JSON-RPC, no `mcp` package), so
  it runs on a fresh Kali box like `scope-guard.py`/`mkreport.py`. Gate:
  `test/check-operator-mcp.sh` (`make operator`, CI job `operator-mcp`); `README.md` has the
  `claude mcp add` registration
- `offensive/scopeguard/` — the **engagement scope guard**: `scope-guard.zsh` turns
  nmap/masscan/nxc/ffuf/feroxbuster/gobuster/nuclei/httpx-toolkit/katana into functions
  that call `scope-guard.py check` against `$ENGAGEMENT/scope/scope.txt` before the binary
  runs, plus the `scope` command. **Fails closed** — keep it that way: any path that cannot
  prove a target in scope refuses. Per-tool flag tables list a flag as value-taking only when
  certain (a boolean listed there would swallow the real target = fail open). Gate:
  `test/check-scope-guard.sh` (`make scope-guard`). The dir is not named `scope/` because
  `.gitignore` blocks that name as engagement data
- `offensive/offensive.conf` — the role layer's tmux bits (the `prefix + e` engagement popup), linked to `~/.config/tmux/role.conf` and sourced last by Core
- `offensive/nvim/handbook.lua` — the nvim reading view the seven reference openers load
  (`-c luafile`, buffer-local only): sections + nested prose folds from the same `++++`/`////`
  markers, F2/F3/F4, title fold lines. It **detaches nvim-ufo** for that buffer — ufo replaces
  any non-marker foldmethod, and `disableFold` alone does not stop it (measured)
- `offensive/tmux/tmux-workbench.sh` — `workbench`/`prefix + W`: shell | handbook / notes.md
  split; finds the box from the nearest `scope/scope.txt` (a binding cannot see `$ENGAGEMENT`).
  The handbook pane is a **filled copy** in the box (`<box>/<file>.filled`: IP/HOSTNAME/DOMAIN
  from scope.txt, VPN IP), never the tracked file, which is public. Right column = nvim
  gutter + 80 exactly. `--fill <book> <dir>` prints the copy's path (the `:ad`-style jumps use it).
  F5/`:Fill` in a copy (handbook.lua) asks for hostname/domain, writes them to scope.txt, fills every copy
  Gate: `test/check-workbench.sh` (`make workbench`, CI job `workbench`)
- `offensive/tmux/tmux-eng.sh` — fuzzy engagement-session switcher (the offensive twin of Core's `tmux-sesh.sh`), invoked by the `prefix + e` popup in `offensive/offensive.conf`
- `PURPLE-TEAM.md` — defensive mirror of `hacktheplanet`: Splunk/Sentinel detections + Windows event-ID reference per attack (from TrustedSec's Actionable Purple Teaming, BH USA 2023)
- `offensive/companion` — **a vendored `git subtree` of [dotgibson/htpx](https://github.com/dotgibson/htpx)** (provenance in `companion.lock`): the structured, ATT&CK-tagged, red↔blue-paired corpus (`entries/red|blue/*.md`) browsed with `htpx` (fzf: pick → preview attack beside its detection → fill `{{slots}}` → `clip`); dir symlinked to `~/companion`. **Same rule as `core/`: do not hand-edit the vendored tree** — it's overwritten on the next sync. Edit upstream in htpx, then run `scripts/sync-companion.sh` (pulls htpx `main` + bumps `companion.lock`; or do the `git subtree pull --prefix=offensive/companion <htpx> main --squash` + lock bump by hand). It's the **source of truth** for the paired slice; `gen-views.sh` generates the marked blocks in `hacktheplanet`/`PURPLE-TEAM.md` from the entries and `.github/workflows/companion.yml` drift-gates them (`hacktheplanet`/`PURPLE-TEAM.md` stay canonical for everything *outside* the markers)
- `offensive/reporting/` — `mkreport.py`, the findings-to-report pipeline: an engagement's
  `report/*.md` (copies of `templates/finding.md`) plus `scope/scope.txt` → Markdown, HTML,
  PDF and an ATT&CK Navigator layer, with each finding's `htpx:` id resolved to its
  techniques and paired blue detection. `example/` is a fictional engagement and the only
  engagement-shaped tree the repo tracks (`.gitignore` carves out exactly its paths);
  `test/check-report.sh` / `make report` builds it, so a companion-sync that renames an
  entry it cites fails there. `mkwriteup.py` (`writeup`) is its practice-box twin: a
  lab's `writeup.md` → a public dotfiles-web `/writeups` page, structured by its `htpx:`
  ids, refusing live boxes and anything flag/hash-shaped; `example-lab/` is its fictional
  fixture, built by `test/check-writeup.sh` / `make writeup`
- `install/offensive-packages.txt` — the apt list `--install` uses **on Kali only**
- `install/corpus-commands.lst` — the classifier `test/check-corpus-commands.sh` reads for
  every red-corpus command the apt manifest cannot account for on its own (renamed
  binaries, deliberately-absent tools, assumed-present commands)
- `install/impacket-binaries.lst` — every `impacket-*` command Kali puts on PATH. Its
  whole purpose is to make an invented binary **fail**: it is why `impacket-petitpotam`
  is rejected (#208). The corpus-commands gate must stay offline, so it reads this
  checked-in roster rather than asking apt; `packages.yml` keeps the roster honest
- `test/check-view-counts.sh` / `make view-counts` — the gate for the hand-typed
  red/blue/projected counts that the four views quote about the vendored corpus
  (`hacktheplanet`, `PURPLE-TEAM.md`, `OFFENSIVE-METHODOLOGY.md`). It re-derives what
  the tree can supply — corpus totals, projected-block counts, and the blue
  no-event-ID count (`event_ids: []`) — and leaves the semantic buckets
  (cloud/C2/Linux, the 68%/75% shares) as reviewable `-` slots. Wired into the
  `Makefile` and `.github/workflows/checks.yml`; the counts go stale on every
  `companion-sync`, which is why the gate exists
- `install/tools.lst` — the host-tool probe list: what `bootstrap.sh` reports on. A
  command belongs here only if the offensive **role layer** probes or invokes it by bare
  name — usually `offensive/offensive.zsh`, but `tmux` is there for `offensive.conf` and
  `offensive/tmux/tmux-eng.sh`. A tool the cheatsheets merely mention does not belong
- `OFFENSIVE-METHODOLOGY.md` — the engagement playbook
- `aliases.md` — the role layer's helper/alias reference (the shell twin of the seven
  field references; documents `htp`/`xdev`/`evade`/`ipp`/`ad`/`c2`/`cloud`/`htpx` and the
  `offensive.zsh` helpers, including why the openers are read-only)
- `bootstrap.sh` — symlinks Core + the offensive role layer; probes host tools; `--install` is opt-in
- `image/` — the **attack box image** (`ghcr.io/dotgibson/attackbox:slim|full`).
  `Containerfile` stacks kali-rolling → dotfiles-Debian at a release tag (`DEBIAN_REF`) →
  this repo, and calls each repo's own `bootstrap.sh`; it must never grow a second
  installer, so a tool belongs in `install/offensive-packages.txt` (full) or
  `image/slim-packages.txt` (slim), not in a `RUN apt-get`. `image/attackbox` is the host
  launcher (bash 3.2-safe for macOS); `image/rootfs/` holds the in-image helpers
  (`attackbox-entry`, `attackbox-wire` for distrobox, the build-CA and apt scripts).
  Gate: `test/check-image.sh` (`make image-test`), run by `.github/workflows/image.yml`
  on native amd64 + arm64 runners before anything is pushed. Bump `DEBIAN_REF` when
  dotfiles-Debian releases; a stale ref is how the image drifts from a bare-metal box
- `core/` — vendored Core (read-only here; edit upstream in dotfiles-core)
