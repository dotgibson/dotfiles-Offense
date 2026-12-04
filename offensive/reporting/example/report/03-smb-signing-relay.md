# Finding: `SMB signing not required, allowing NTLM relay`

- **Severity:** High
- **Affected asset(s):** 41 of 44 Windows hosts in `192.0.2.0/24`
- **Status:** Open
- **ATT&CK:**
- **htpx:** ntlm-relay-ntlmrelayx

## Summary

Most workstations and servers accept SMB connections that are not signed, so an
attacker on the network can forward a victim's login to another machine and act
as that victim there.

## Impact

Captured authentication from an IT administrator's workstation was relayed to
`file01`, giving local administrator rights and access to the finance share.

## Evidence

```sh
nxc smb 192.0.2.0/24 --gen-relay-list relay.txt
impacket-ntlmrelayx -tf relay.txt -smb2support -socks
```

`relay.txt` listed 41 hosts. A relayed session for `CORP\it_admin` authenticated
to `file01` as a local administrator.

## Remediation

- Set "Microsoft network server: Digitally sign communications (always)" to
  Enabled through Group Policy for all hosts.
- Disable LLMNR and NBT-NS, which supplied the victim authentication.

## References

- <https://learn.microsoft.com/troubleshoot/windows-server/networking/overview-server-message-block-signing>
