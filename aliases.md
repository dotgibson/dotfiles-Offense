# Offense Aliases Cheat Sheet

Aliases sourced from three layers: `core/` (Core), your **OS-native layer**
(`dotfiles-Debian`'s `os/debian.zsh` on Kali/Debian/Ubuntu), and
`offensive/offensive.zsh` (this repo's engagement layer). See `core/` for the full
Core alias reference (modern CLI, git, safety nets).

**The OS-layer aliases are no longer documented here.** `apt*`, `pbcopy`/`pbpaste`,
the WSL2 verbs and `dotsync` moved to `dotfiles-Debian` with the rest of the
OS-native layer — see [its docs][debian] rather than a copy that would drift.

[debian]: https://github.com/dotgibson/dotfiles-Debian

---

## Offensive Layer

Aliases and functions live in `offensive/offensive.zsh`. Most tool shortcuts are
guarded by `HAVE_*` detection flags and activate only when the tool is installed;
a few (e.g. `lhost`, `ttyup`) are unguarded.

### Directories

Paths the offensive layer exports. The three data paths are defaults (`: "${VAR:=…}"`)
applied when this stage loads at band 85, so an override has to exist **before** then:
export it from `~/.zshenv` or the environment. Host-local `99-local.zsh` loads at band 95,
too late. `$DOTFILES_OFFENSE` is resolved, not defaulted.

| Variable            | Default                | What it is                                                                                     |
| ------------------- | ---------------------- | ---------------------------------------------------------------------------------------------- |
| `$ENGAGEMENTS_DIR`  | `~/engagements`        | Engagement data root — deliberately **outside** the repo so client material is never committed |
| `$LABS_DIR`         | `~/labs`               | Practice-box root (`mklab` / `labs`) — kept separate from client engagements, also outside the repo |
| `$ATTACKBOX_VPN`    | `~/.config/attackbox/vpn` | VPN profile dir `vpnup` reads (`*.ovpn`); shared with the attack box's mount                 |
| `$SECLISTS_DIR`     | `/usr/share/seclists`  | SecLists install path (Kali default); the `seclists` alias `cd`s here                          |
| `$WORDLISTS_DIR`    | `/usr/share/wordlists` | Kali's packaged wordlist tree (rockyou et al.)                                                 |
| `$DOTFILES_OFFENSE` | this checkout          | Resolved from the `85-offensive.zsh` symlink, so it is right wherever you cloned it            |

| Alias     | Expands To               | What it is                                                                                                                                   |
| --------- | ------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------- |
| `offsync` | `cd "$DOTFILES_OFFENSE"` | Jump to this checkout. **Not** `dotsync` — that belongs to the OS-native layer (band 80), and reusing the name here would silently shadow it |

### Tool Shortcuts

| Alias      | Expands To           | Requires             |
| ---------- | -------------------- | -------------------- |
| `smb`      | `nxc smb`            | NetExec              |
| `ldap`     | `nxc ldap`           | NetExec              |
| `winrm`    | `nxc winrm`          | NetExec              |
| `msf`      | `msfconsole -q`      | Metasploit           |
| `sliver`   | `sliver-client`      | Sliver C2            |
| `seclists` | `cd "$SECLISTS_DIR"` | seclists dir present |

### Cheat Sheet Openers

Each `~/<name>` is a symlink to a file **tracked in this public repo**, so the six
vim-folded references open **read-only** by default — an errant `:w` would otherwise
commit whatever is in the buffer. Pass `-w` to edit the reference itself.
To fill in real target values, `sed` a copy into `$ENGAGEMENT` (recipe at the top of
`hacktheplanet`) — never substitute them into the buffer.

| Command              | Opens                                                                                                             | File              |
| -------------------- | ----------------------------------------------------------------------------------------------------------------- | ----------------- |
| `htp` / `htp -w`     | HackThePlanet — CTF/HTB/engagement command reference                                                              | `~/hacktheplanet` |
| `xdev` / `xdev -w`   | ExploitDev — stack/SEH overflows, shellcode, DEP/ASLR                                                             | `~/exploitdev`    |
| `evade` / `evade -w` | Evasion — AV/AMSI/AppLocker bypass, process injection                                                             | `~/evasion`       |
| `ipp` / `ipp -w`     | IppSec — engagement methodology & recon loop                                                                      | `~/ippsec`        |
| `ad` / `ad -w`       | ActiveDirectory — AD & Entra ID attack paths (ADCS ESCs, Kerberos/delegation, ACL abuse, relay, trusts, Entra)    | `~/ad`            |
| `c2` / `c2 -w`       | C2 pack — Sliver + AdaptixC2 listener profiles, channel choice & OPSEC (pairs with `c2up`/`c2down`)               | `~/c2`            |
| `cloud` / `cloud -w` | Cloud — AWS IAM privesc + Pacu, Azure/Entra tokens + AzureHound, the ARM resource plane, cloud-detection truths   | `~/cloud`         |
| `htpx`               | Companion — ATT&CK-tagged red↔blue corpus (fzf: pick → preview attack beside detection → fill `{{slots}}` → clip) | `~/companion`     |

Opened through these helpers in nvim, every reference gets the same three keys
(`offensive/nvim/handbook.lua`): **F2** opens or closes the section under the
cursor, **F3** closes every section or opens them all, and **F4** hides or shows the
explanation lines, so an open section shows its commands side by side. A closed
section's row shows its title. In a box's filled copy (from `workbench`), **F5** asks
for the hostname and domain you enumerated and fills them in everywhere. On a Mac
keyboard these are fn+F2 to fn+F5 unless the
function keys are set to standard. `za`, `zM` and `zR` work as before.

### Scope Guard

`nmap`, `masscan`, `nxc`/`netexec`, `ffuf`, `feroxbuster`, `gobuster`, `nuclei`,
`httpx-toolkit` and `katana` are shell functions that check every target against
`$ENGAGEMENT/scope/scope.txt` before the real binary runs. An out-of-scope or
excluded target refuses the **whole** command, and so does anything the guard
cannot prove: no active engagement, an empty `IN SCOPE`, an unparseable entry, a
hostname with a netmask, a CIDR that only partly fits. Hostnames are matched by
name and never resolved; `*.acme.example` covers subdomains, not the apex. Piped
targets (`subfinder | nuclei`) are buffered, checked, then replayed into the tool.
Every decision lands in `scope/scope-guard.log` — targets and reasons, never the
argv, which carries `nxc` passwords. The helpers that call these tools
(`nmapsweep`, `bhce`, `smb`/`ldap`/`winrm`) are guarded for free.

| Command              | Purpose                                                                                    |
| -------------------- | ------------------------------------------------------------------------------------------ |
| `scope`              | Print the parsed scope (`IN` / `OUT`)                                                      |
| `scope test <t>…`    | `IN`/`OUT` verdict per target; runs nothing                                                |
| `scope targets`      | In-scope IP space minus `OUT SCOPE`, one CIDR per line (`> scans/targets.txt`, then `-iL`) |
| `scope edit`         | Open the scope file in `$EDITOR`                                                           |
| `scope log`          | Page the decision log                                                                      |
| `command nmap …`     | The visible bypass — runs the binary unguarded                                             |

A CIDR that overlaps an `OUT SCOPE` range is refused unless the same command
excludes it (`nmap 10.10.0.0/16 --exclude 10.10.5.0/24`). A run with no visible
target is refused too (only help/version/update calls are target-free), as are
flags that load targets the guard cannot read: `nmap -iR`/`--resume`, `masscan -c`,
`ffuf -config`, `feroxbuster --resume-from`, `nuclei -uncover`. Fuzzing a whole
hostname label (`FUZZ.acme.example`, `gobuster dns -d`) needs `*.acme.example`
in scope with no exclusion beneath it; a keyword inside a label is refused. Override the wrapped
list with `SCOPE_GUARD_TOOLS=(…)` before the layer loads.

### Helper Functions

The three that write engagement data — `note`, `logshell`, `bhce` — resolve their
target via `$ENGAGEMENT` (set by `mkengagement` / `eng`). With it unset they
**refuse to run inside a git work tree** rather than falling back to `$PWD`, so a
stray `note` can't land client data in a checkout. Outside a repo the `$PWD`
fallback still applies; to write into a repo deliberately, say
`ENGAGEMENT="$PWD" note "…"`. `nmapsweep` shares that same work-tree guard
(`_eng_writeroot`), but always writes its captures to `./nmap/` under `$PWD` — it
does **not** redirect into `$ENGAGEMENT` even when that is set.

| Function                                    | Purpose                                                                                                                                                                                        |
| ------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `lhost [iface]`                             | Print attacker IP — prefers VPN (tun0/tun1/tap0/wg0), falls back to default route                                                                                                              |
| `hethttp [port]`                            | Delivery web server on 0.0.0.0 (port default 8000), callback URL via `lhost`; refuses inside a git work tree unless `HETHTTP_FORCE=1`                                                          |
| `workbench [handbook]`                      | Split this tmux window for working the active box: shell left, the right column exactly nvim's gutter plus 80 columns (`WORKBENCH_RIGHT_WIDTH` overrides), handbook top right (`htp` by default; or `ad`, `ipp`, `xdev`, `evade`, `c2`, `cloud`), the box's `notes.md` bottom right. The handbook pane is the box's own copy, `<box>/<file>.filled`, made on first use with `<ip_address>`/`<dc-ip>`, `<hostname>`, `<domain>` and `<your-ip>` filled from `scope/scope.txt` (`IN SCOPE`, `HOSTNAME`, `DOMAIN`) and your VPN address; it is yours to edit, and the tracked reference never sees the IP. `:ad`, `:ipp` and the other jumps open the filled copy too. Once enumeration names the host and domain, F5 (or `:Fill`) in the copy asks for them and fills every handbook copy in the box plus `scope.txt`. Same as `prefix + W`. Finds the box from `scope/scope.txt`; refuses outside one |
| `note [text]`                               | Append timestamped entry to engagement `notes.md`; no args opens it in `$EDITOR`                                                                                                               |
| `ttyup`                                     | Print the TTY stabilisation sequence with attacker rows/cols pre-filled                                                                                                                        |
| `cde`                                       | `cd` to the active `$ENGAGEMENT` directory                                                                                                                                                     |
| `rocks <query…>`                            | Open ippsec.rocks search in browser (xdg-open / wslview / explorer.exe); the query is required                                                                                                 |
| `nmapsweep <target>`                        | `nmap -sCV -T4 -oA nmap/<target>` into `./nmap/` (`/` and `:` each sanitized to `_`)                                                                                                           |
| `bhce <dc> <user> <pass\|:NThash\|op://path\|-> [domain]` | BloodHound CE collection via `nxc ldap`, output to `loot/bloodhound/`                                                                                                                          |
| `mkengagement <name>`                       | Create dated engagement workspace — creates `scope/scope.txt` first for ROE                                                                                                                    |
| `mklab <box> [target] [platform]`           | Create a practice-box workspace under `$LABS_DIR`; seeds the target into `scope.txt` (scope guard then passes it) and a cert-tagged `writeup.md`; sets `$ENGAGEMENT`                            |
| `labs`                                      | fzf picker to jump between practice boxes; sets `$ENGAGEMENT` (the lab twin of `eng`)                                                                                                          |
| `vpnup [profile]`                           | Bring up a lab/engagement OpenVPN tunnel from `$ATTACKBOX_VPN` (sudo; daemon), wait for the tun, print your attack IP; requires `openvpn`                                                      |
| `vpndown`                                   | Tear down the tunnel `vpnup` started (by its pidfile)                                                                                                                                          |
| `c2up [sliver\|adaptix]`                     | Start a C2 team server in `$ENGAGEMENT/c2/<fw>/` (logged, PID-file; seeds listener profiles on first use); no arg picks whichever is installed; prints the callback host                       |
| `c2down [sliver\|adaptix\|all]`              | Stop the C2 team server(s) this engagement started (by PID file)                                                                                                                              |
| `labbox [args…]`                            | Stand up/rejoin the attack box aimed at `$LABS_DIR` with `--vpn`, under its own container name; thin wrapper over the `attackbox` launcher (must be on PATH)                                   |
| `mkreport [dir]`                            | Build the report from `report/*.md` findings into `report/build/` (Markdown, HTML, PDF, ATT&CK layer); `--check` validates only, `--draft` builds despite errors. See `offensive/reporting/README.md` |
| `writeup [box\|dir]`                       | Turn a retired / own-lab box's `writeup.md` into a dotfiles-web page in `$DOTFILES_WEB/src/content/writeups/` (htpx ids → ATT&CK + paired detection on the site); refuses live boxes, unfilled sections and anything flag- or hash-shaped. `--check`, `--stdout`, `--force` |
| `eng`                                       | fzf picker to jump between existing engagements; sets `$ENGAGEMENT`                                                                                                                            |
| `logshell`                                  | Record terminal session via `script` to `notes/session-<timestamp>.log`                                                                                                                        |
| `redup`                                     | Manual, opt-in refresh of fast-moving offensive tools (nuclei templates always + its engine only where that build carries `-update`, which Kali's packaged nuclei does not; katana on the same terms plus a writable-binary check, since Kali leaves its updater in place; searchsploit exploit-DB) — attacker box only, never mid-engagement; apt-packaged tools update via `up` |
