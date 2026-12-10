# operator — the engagement toolkit as an MCP server

`operator-mcp.py` exposes the offensive role layer to an MCP client (Claude Code, or any
agent that speaks MCP over stdio). It hands the agent the three things this repo already
owns — the **htpx corpus**, the **engagement notes**, and **scope-guarded recon** — and
nothing that goes around their guards.

It is the agent-facing twin of the shell helpers in `offensive/offensive.zsh`: the same
scope guard (`offensive/scopeguard/`), the same `$ENGAGEMENT` write discipline
(`_eng_writeroot`), the same read-only corpus (`offensive/companion/`). An agent driving
an engagement gets the operator's guardrails, not a way past them.

## Why it exists

AI-assisted testing is arriving whether the guardrails do or not. The usual pattern wires
an agent straight to a shell, which means a fat-fingered octet or a stale target reaches a
client's out-of-scope host with nothing in the way. This server's answer is the scope
guard that already protects the shell: every tool that could touch a target or write to
disk **fails closed**, and the one tool that runs a binary runs it only after
`scope-guard.py check` clears every target in its argv.

## The tools

| Tool | What it does | Needs an engagement? |
| --- | --- | --- |
| `htpx_search` | Search the red corpus by query / tactic / technique / platform | no |
| `htpx_get` | Read one red entry — the attack, its commands, its paired detection | no |
| `scope_show` | Print the active engagement's parsed scope | yes |
| `scope_test` | Classify targets IN/OUT (never resolves DNS) | yes |
| `engagement_status` | Active engagement, loaded scope, recent notes | reports when none |
| `note` | Append a timestamped note to `$ENGAGEMENT/notes.md` | yes (fails closed) |
| `recon` | Run a recon tool **after** the scope guard clears its argv | yes (fails closed) |

`recon` takes a tool name off a fixed allowlist — `nmap`, `masscan`, `nxc`/`netexec`,
`ffuf`, `feroxbuster`, `gobuster`, `nuclei`, `httpx-toolkit`, `katana` (exactly the set the
scope guard wraps) — and an argv **list**. There is no shell and no "run any command" tool,
on purpose: a tool the guard cannot vet is a tool this server will not launch. For anything
else, use the terminal, where the operator can see it.

## Guard posture (the part that must not regress)

- **Fail closed.** No active engagement means no scope file, which means nothing is
  authorized — so `recon` and `note` refuse. `recon` also refuses any argv the scope guard
  would refuse, and says so without running the binary.
- **No DNS.** Hostnames are matched by name by the scope guard; this server resolves
  nothing.
- **Append-only, in-tree.** `note` writes only to the active engagement's `notes.md`, the
  same file the `note` helper writes — never to an arbitrary path.
- **A guardrail, not a sandbox.** The same caveat the scope guard carries: an operator with
  a shell can always run a binary directly. This stops the agent from fat-fingering scope,
  not a determined human.

`test/check-operator-mcp.sh` (`make operator`, CI job `operator-mcp`) proves all of this,
including that an out-of-scope `recon` leaves a stub scanner on `PATH` unrun.

## Register it with Claude Code

Launch it **from an active engagement** so it inherits `$ENGAGEMENT` (set by
`mkengagement` / `eng`):

```sh
eng                      # pick/activate the engagement (sets $ENGAGEMENT)
claude mcp add operator -- python3 "$DOTFILES_OFFENSE/offensive/operator/operator-mcp.py"
```

Or pin the engagement in the MCP config's `env`, so the server always targets one tree
regardless of where the client starts it (`.mcp.json`):

```json
{
  "mcpServers": {
    "operator": {
      "command": "python3",
      "args": ["offensive/operator/operator-mcp.py"],
      "env": { "ENGAGEMENT": "/home/you/engagements/acme-2026-12" }
    }
  }
}
```

The corpus tools work with no engagement; the rest report or refuse until one is active.
Relaunch the server after switching engagements so it picks up the new `$ENGAGEMENT`.

## Requirements

Python 3.8+ standard library only — no pip, no `mcp` package — so it runs on a fresh Kali
box exactly like `scope-guard.py` and `mkreport.py`. The recon binaries are optional: a
cleared command for a tool that is not installed says so rather than failing.
