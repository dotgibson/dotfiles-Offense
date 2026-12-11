<!--
  writeup.md — practice-box write-up scaffold (HTB / PG / CTF, cert prep).
  Seeded into a lab by `mklab` with {{BOX}}/{{PLATFORM}}/{{TARGET}}/{{DATE}} filled in.
  The half-written page you fill AS YOU GO (the `note` habit from ~/ippsec applied to
  study), and the input `writeup` turns into a site page.

  It is a LAB artifact under ~/labs — NOT a client deliverable (that's mkreport +
  templates/finding.md). Keep retired-box write-ups honest: platform ToS allows write-ups
  for retired/own boxes; never publish live-box spoilers or anything under NDA.

  PUBLISHING: `writeup` (offensive/reporting/mkwriteup.py) turns this file into a page for
  dotfiles-web's /writeups. It refuses unless Status is `retired` or `own-lab`, every
  section below that it needs is filled, and nothing in the body looks like a flag or a
  hash (write <redacted>). The htpx ids are what the site structures the page on: each
  becomes a row with its ATT&CK tactic, the paired detection and its purple-loop state.

  CERT TAGS below map the box to what you're studying, so `labs` and a future
  `writeup` filter can surface "everything I did for CRTO". Keep the tags that fit,
  delete the rest.
-->
# {{BOX}} — {{PLATFORM}}

- **Target:** {{TARGET}}
- **Date:** {{DATE}}
- **Status:** <!-- retired | own-lab — anything else will not publish -->
- **Difficulty / OS:** <!-- e.g. Easy / Windows -->
- **Cert tags:** <!-- OSCP CPTS CRTO OSEP PNPT eWPT CARTP -->
- **ATT&CK:** <!-- extra technique ids the htpx ids don't cover, e.g. T1190 — optional -->
- **htpx:** <!-- red entry ids you exercised, e.g. asreproast-getnpusers, dcsync-secretsdump (browse with `htpx`) -->

## TL;DR

<!-- One paragraph: the path from nothing to root. Write this LAST, from the notes. -->

## Recon

<!-- nmapsweep output, services, the one thing that mattered. What did the map say? -->

## Foothold

<!-- Initial access: the vuln, the exact request/command, the shell you got. -->

## Privilege escalation

<!-- The local → root/SYSTEM/DA path. Why it worked. -->

## Loot & proof

<!-- Flags, creds (reference loot/, never paste live secrets into a page you'll publish). -->

## Lessons / technique index

<!-- The reusable takeaway: the technique name, the detection it would trip (PURPLE-TEAM.md
     / htpx blue pair), and what you'd search next time (`rocks <keyword>`). This section is
     the point — it's what turns a solved box into something you can recall under exam pressure. -->
