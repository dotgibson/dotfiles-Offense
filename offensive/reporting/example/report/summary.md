Example Corp engaged the assessor for an internal network penetration test of the
`corp.example` Active Directory environment. Starting from a single unprivileged
domain account, the assessor reached **Domain Admin within one day** by chaining a
misconfigured certificate template (F-01) with weak service-account credentials
(F-02).

The most valuable fixes, in order:

1. Remove the enrollee-supplied subject flag from the `UserAuthCert` template.
2. Move service accounts to gMSAs, or rotate them to 25+ character random passwords.
3. Require SMB signing on every host, not only domain controllers.
