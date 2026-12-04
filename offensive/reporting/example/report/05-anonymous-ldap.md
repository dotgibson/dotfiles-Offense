# Finding: `Domain users and groups enumerable without strong logging`

- **Severity:** Low
- **Affected asset(s):** Domain controllers `dc01`, `dc02`
- **Status:** Remediated
- **ATT&CK:** T1087.002, T1069.002
- **htpx:**

## Summary

Directory queries that list every user and group did not raise any alert. The
client enabled directory-service access auditing during the test.

## Impact

Reconnaissance that precedes most domain attacks went unnoticed, which removes an
early chance to catch an intruder.

## Evidence

`bloodhound-ce-python -c All` completed against both domain controllers without a
SOC alert. Event 4662 auditing was not configured.

## Remediation

Enable "Audit Directory Service Access" and alert on high-volume LDAP queries from
non-administrative hosts. Remediated on 2026-12-04 and verified by re-running the
collection, which raised an alert.
