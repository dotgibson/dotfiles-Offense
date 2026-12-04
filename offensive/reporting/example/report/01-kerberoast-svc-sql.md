# Finding: `Kerberoastable service account with a crackable password`

- **Severity:** High
- **Affected asset(s):** `svc_sql@corp.example` (SPN `MSSQLSvc/sql01.corp.example:1433`)
- **Status:** Open
- **ATT&CK:**
- **htpx:** kerberoast-getuserspns

## Summary

Any domain user can request a Kerberos ticket for the SQL service account and
crack its password offline. The password fell in under ten minutes.

## Impact

`svc_sql` is a local administrator on `sql01` and `sql02`, which hold the HR
database. An attacker with any domain login reaches that data without touching
the network again after the ticket request.

## Evidence

Ticket requested with the low-privilege account `jdoe`:

```sh
impacket-GetUserSPNs corp.example/jdoe -dc-ip 192.0.2.10 -request -outputfile svc.tgs
```

The hash cracked with `hashcat -m 13100` against `rockyou.txt` plus the best64
rules in 9m14s. Recovered password: `Summer2024!` (redacted in the client copy).

## Reproduction

1. Authenticate as any domain user.
2. Run `impacket-GetUserSPNs` with `-request` against a domain controller.
3. Crack the resulting `$krb5tgs$23$` hash offline with hashcat mode 13100.

## Remediation

- Convert `svc_sql` to a group Managed Service Account (gMSA), which rotates a
  120-character password automatically.
- Until then, set a random password of at least 25 characters and enforce AES-only
  Kerberos (`msDS-SupportedEncryptionTypes = 0x18`) so RC4 tickets are not issued.

## References

- <https://learn.microsoft.com/windows-server/security/group-managed-service-accounts/group-managed-service-accounts-overview>
