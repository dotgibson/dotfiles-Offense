# mkreport — findings to a finished report

`mkreport` turns the findings you write during an engagement into the deliverable:
an assembled Markdown report, a self-contained HTML file, a PDF and an
[ATT&CK Navigator](https://mitre-attack.github.io/attack-navigator/) layer. It reads
the workspace `mkengagement` creates and the two templates this repo already ships,
so there is no new format to learn.

```text
$ENGAGEMENT/
  scope/scope.txt        CLIENT, AUTH REF, WINDOW, IN/OUT SCOPE → "Engagement overview"
  report/summary.md      optional executive summary (free Markdown)
  report/*.md            one copy of templates/finding.md per finding
  report/findings/*.md   (same, if you prefer a subdirectory)
  screenshots/           referenced from a finding as ../screenshots/<file>
  report/build/          ← mkreport writes here
```

## Use

```sh
cde                                           # into the active engagement
cp ~/.config/offensive/templates/finding.md report/01-kerberoast.md
nvim report/01-kerberoast.md                  # fill it in
mkreport --check                              # validate, write nothing
mkreport                                      # build everything into report/build/
mkreport --format html --author "G. Allen"    # just the HTML
mkreport --draft                              # stamp DRAFT; builds despite errors
```

With no path it reads `$ENGAGEMENT`; pass a directory to build any other tree.

Like `note` and `logshell`, it will not write engagement data where git can commit
it: if any default output file inside a git work tree is tracked or not
git-ignored, it refuses (exit 2). Pass `--out DIR`, or ignore that path in a
private repo that is meant to hold it.

## Linking a finding to ATT&CK and a detection

The finding template has two optional fields:

```markdown
- **ATT&CK:** T1558.003
- **htpx:** kerberoast-getuserspns
```

`htpx:` names a red entry in the [htpx](https://github.com/dotgibson/htpx) corpus
vendored at `offensive/companion/entries/` (browse it with `htpx`). mkreport takes
the entry's ATT&CK tactic and techniques and follows its `pair:` to the blue
detection, which lands in the finding as **Detection guidance**: the detection's
explanation, event IDs and query. The client gets a fix *and* a way to see the next
attempt. `ATT&CK:` adds technique ids by hand, for findings the corpus does not
cover. Both accept a comma-separated list.

## What the validation catches

Errors stop the build (exit 1) unless you pass `--draft`:

- a section still holding the template's text, or a `<placeholder>` (backticked or
  bare) anywhere outside a code block; `<redacted>` is allowed
- severity left as `Critical / High / Medium / Low / Info`
- no affected asset
- an `htpx:` id the vendored corpus does not have
- an `ATT&CK:` value that is not a technique id (`T1234` or `T1234.001`)

Warnings print but do not stop it: unset status (reported as Open), a blank
`CLIENT`, a finding with no technique, and text that looks like an unredacted
secret (an LM:NT hash pair, a private key block, an AWS key id, a Kerberos TGS
hash).

## Output

| File | Needs |
| ---- | ----- |
| `<engagement>-report.md` | nothing (Python 3 stdlib) |
| `<engagement>-report.html` | `pandoc` |
| `<engagement>-report.pdf` | `pandoc` plus one of `weasyprint`, `wkhtmltopdf`, `typst` or a LaTeX engine |
| `<engagement>-attack-layer.json` | nothing |

Links and images in a finding are relative to the finding itself
(`../screenshots/proof.png`); mkreport rebases them onto the output directory, so
the Markdown, HTML and PDF all find the file.

Findings are sorted by severity and numbered `F-01`, `F-02`… The HTML embeds its
CSS and images, so it is one file you can email. weasyprint and wkhtmltopdf render
that same HTML, so the PDF matches it; the LaTeX and typst fallbacks use pandoc's
default look. On Kali: `sudo apt install pandoc weasyprint`.

## The example

`example/` is a fictional engagement (RFC 5737 addresses, `*.example` names) with
five findings, a scope sheet and a summary. `make report` builds it and checks the
result (`test/check-report.sh`), so a companion sync that renames an entry it cites
fails in CI rather than on a client deliverable. To see the output:

```sh
python3 offensive/reporting/mkreport.py offensive/reporting/example --out /tmp/example-report
```

It is the only engagement-shaped tree the repo tracks, and `.gitignore` carves out
exactly its paths. Real engagement data still never belongs here.

## Write-ups: `mkwriteup`

`mkwriteup.py` (shell: `writeup [box]`) is the practice-box twin. `mklab` seeds
`$LABS_DIR/<box>/writeup.md`; once the box is retired, or it is your own lab, set
`Status:` and the `htpx:` ids you used, and run:

```sh
writeup sandpiper --check      # validate only
writeup sandpiper              # → $DOTFILES_WEB/src/content/writeups/sandpiper.md
```

`$DOTFILES_WEB` falls back to `~/code/dotgibson/dotfiles-web` when that checkout
exists. The page goes to a **public** site, so the gate refuses: a `Status:` other than
`retired` / `own-lab`; an empty TL;DR, Foothold or Lessons section; any `{{…}}` or
`<…>` prompt; an htpx id the vendored corpus does not have, or a blue one; and anything
that looks like a flag or credential artefact (a 32-hex token, `HTB{…}`, an LM:NT pair,
a Kerberos hash, a private key, an AWS key id). Write `<redacted>` instead. A
password value only warns, since retired boxes' default creds are fair game.

The site reads the page's `htpx:` list and shows, per attack, its ATT&CK tactic, the
paired detection and whether the purple loop has proved it fires. Commit the page in
dotfiles-web; its build fails on an htpx id its own corpus copy does not know.

`example-lab/` is a fictional box (`make writeup` builds it and checks every refusal):

```sh
python3 offensive/reporting/mkwriteup.py offensive/reporting/example-lab --stdout
```
