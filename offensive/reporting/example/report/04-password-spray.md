# Finding: `Seasonal passwords accepted by domain password policy`

- **Severity:** Medium
- **Affected asset(s):** `corp.example` domain password policy; 3 user accounts
- **Status:** Open
- **ATT&CK:**
- **htpx:** password-spray-kerbrute

## Summary

The password policy allows predictable passwords such as a season plus a year.
One guess per account found three valid logins.

## Impact

Three additional footholds, one of them in the helpdesk group, which can reset
passwords for most standard users.

## Evidence

A single round of `Winter2026!` against 812 enabled accounts, within the agreed
lockout constraint:

```sh
kerbrute passwordspray -d corp.example --dc 192.0.2.10 users.txt 'Winter2026!'
```

## Remediation

- Deploy a banned-password list (Entra Password Protection on-premises or an
  equivalent filter) that blocks seasons, the company name and keyboard walks.
- Raise the minimum length to 14 characters.

## References

- <https://pages.nist.gov/800-63-4/sp800-63b.html>
