#!/usr/bin/env python3
# test/test_scope_guard.py — unit tests for offensive/scopeguard/scope-guard.py.
# Run via test/check-scope-guard.sh (or: python3 test/test_scope_guard.py). Run it as a
# SCRIPT, not `-m unittest test/...`: on Python 3.14 the path maps to `test.test_scope_guard`,
# and the stdlib `test` package shadows this directory.
#
# The cases are grouped by the promise they hold the guard to: the scope file parses the
# way mkengagement writes it, in-scope targets pass, everything else refuses, and every
# "cannot tell" path refuses too (fail closed).
import importlib.util
import io
import os
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout

HERE = os.path.dirname(os.path.abspath(__file__))
GUARD = os.path.join(HERE, "..", "offensive", "scopeguard", "scope-guard.py")
_spec = importlib.util.spec_from_file_location("scope_guard", GUARD)
sg = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(sg)

# Shaped exactly like mkengagement's template, filled in.
SCOPE = """\
ENGAGEMENT : 20261204-acme
CREATED    : 2026-12-04T05:00:00+00:00
CLIENT     : ACME
AUTH REF   : SOW-123      # contract / ROE / authorization-letter reference
WINDOW     : 2026-12-04 08:00 – 2026-12-18 17:00 CST

IN SCOPE   : 10.10.0.0/16, app.acme.example   # web app
             *.corp.acme.example
             10.20.0.5-10.20.0.40
             https://portal.acme.example/login
             2001:db8:10::/48

OUT SCOPE  : 10.10.5.0/24          # prod DB segment
             mail.corp.acme.example
             2001:db8:10:5::/64

CONSTRAINTS: no DoS, 192.0.2.1 is the client's SOC — this line is not scope
EMERGENCY  : soc@acme.example
"""


class GuardCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name
        self.scope_path = self.write("scope.txt", SCOPE)
        self.log = os.path.join(self.dir, "scope-guard.log")

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, name, text):
        p = os.path.join(self.dir, name)
        with open(p, "w", encoding="utf-8") as fh:
            fh.write(text)
        return p

    def check(self, tool, *argv, scope=None, stdin=None):
        args = ["--scope", scope or self.scope_path, "--log", self.log, "check", "--tool", tool]
        if stdin is not None:
            args.append("--stdin-targets")
        args += ["--", *argv]
        err = io.StringIO()
        old = sg.sys.stdin
        if stdin is not None:
            sg.sys.stdin = io.StringIO(stdin)
        try:
            with redirect_stderr(err):
                rc = sg.main(args)
        finally:
            sg.sys.stdin = old
        return rc, err.getvalue()

    def assertAllowed(self, tool, *argv, **kw):
        rc, err = self.check(tool, *argv, **kw)
        self.assertEqual(rc, 0, "expected ALLOW for %s %s, got: %s" % (tool, argv, err))

    def assertRefused(self, tool, *argv, why=None, **kw):
        rc, err = self.check(tool, *argv, **kw)
        self.assertNotEqual(rc, 0, "expected REFUSE for %s %s" % (tool, argv))
        if why:
            self.assertIn(why, err)
        return err

    def log_lines(self):
        if not os.path.exists(self.log):
            return []
        with open(self.log, encoding="utf-8") as fh:
            return fh.read().splitlines()


class TestScopeParsing(GuardCase):
    def test_parses_mkengagement_layout(self):
        s = sg.Scope(self.scope_path)
        self.assertIn("app.acme.example", [str(h) for h in s.in_hosts])
        self.assertIn("*.corp.acme.example", [str(h) for h in s.in_hosts])
        self.assertIn("portal.acme.example", [str(h) for h in s.in_hosts])  # URL → host
        self.assertIn("mail.corp.acme.example", [str(h) for h in s.out_hosts])
        self.assertEqual(len([n for n in s.out_nets if n.version == 6]), 1)

    def test_other_labels_end_the_section(self):
        # 192.0.2.1 sits on the CONSTRAINTS line and must not become scope.
        self.assertRefused("nmap", "192.0.2.1", why="not in IN SCOPE")

    def test_unfilled_template_refuses(self):
        p = self.write("empty.txt", "IN SCOPE   :          # hosts / CIDRs\n\nOUT SCOPE  :\n")
        self.assertRefused("nmap", "10.10.1.1", scope=p, why="IN SCOPE is empty")

    def test_garbage_entry_refuses_everything(self):
        p = self.write("bad.txt", "IN SCOPE : 10.10.0.0/16 not_a$host\n")
        self.assertRefused("nmap", "10.10.1.1", scope=p, why="line 1")

    def test_missing_scope_file_refuses(self):
        self.assertRefused("nmap", "10.10.1.1", scope=os.path.join(self.dir, "nope.txt"), why="cannot read")

    def test_no_engagement_refuses(self):
        env = {k: os.environ.pop(k) for k in ("ENGAGEMENT", "SCOPE_FILE") if k in os.environ}
        try:
            err = io.StringIO()
            with redirect_stderr(err):
                rc = sg.main(["--log", self.log, "check", "--tool", "nmap", "--", "10.10.1.1"])
            self.assertEqual(rc, 1)
            self.assertIn("no active engagement", err.getvalue())
        finally:
            os.environ.update(env)

    def test_uppercase_ipv6_is_not_a_label(self):
        p = self.write("v6.txt", "IN SCOPE :\n  FE80::1\n")
        self.assertAllowed("nmap", "-6", "fe80::1", scope=p)


class TestIPs(GuardCase):
    def test_in_scope_address_and_subnet(self):
        self.assertAllowed("nmap", "-sCV", "-p", "80,443", "10.10.1.5")
        self.assertAllowed("nmap", "10.10.1.0/24")

    def test_out_of_scope_address(self):
        self.assertRefused("nmap", "10.11.0.1", why="not in IN SCOPE")

    def test_excluded_address(self):
        self.assertRefused("nmap", "10.10.5.9", why="OUT SCOPE 10.10.5.0/24")

    def test_cidr_overlapping_exclusion_refuses(self):
        self.assertRefused("nmap", "10.10.0.0/16", why="overlaps OUT SCOPE")

    def test_cidr_overlapping_exclusion_allowed_with_tool_exclude(self):
        self.assertAllowed("nmap", "10.10.0.0/16", "--exclude", "10.10.5.0/24")
        self.assertAllowed("nmap", "10.10.0.0/16", "--exclude=10.10.4.0/23")
        self.assertAllowed("masscan", "10.10.0.0/16", "--exclude", "10.10.5.0/24", "-p", "445")

    def test_partial_cidr_refuses(self):
        self.assertRefused("nmap", "10.10.0.0/15", why="only partly inside")

    def test_ipv4_range_scope_entry(self):
        self.assertAllowed("nmap", "10.20.0.5")
        self.assertAllowed("nmap", "10.20.0.40")
        self.assertRefused("nmap", "10.20.0.41")

    def test_nmap_octet_ranges(self):
        self.assertAllowed("nmap", "10.10.1-2.1-50")
        self.assertRefused("nmap", "10.10.4-5.1", why="OUT SCOPE")
        self.assertRefused("nmap", "10.*.*.*", why="split it")

    def test_ipv6(self):
        self.assertAllowed("nmap", "-6", "2001:db8:10:1::5")
        self.assertRefused("nmap", "-6", "2001:db8:10:5::5", why="OUT SCOPE")

    def test_one_bad_target_refuses_the_whole_run(self):
        self.assertRefused("nmap", "10.10.1.1", "10.11.0.1")


class TestHostnames(GuardCase):
    def test_exact_and_wildcard(self):
        self.assertAllowed("nuclei", "-u", "https://app.acme.example")
        self.assertAllowed("nuclei", "-u", "https://dc01.corp.acme.example")

    def test_wildcard_does_not_cover_apex(self):
        self.assertRefused("nuclei", "-u", "https://corp.acme.example", why="not listed")

    def test_excluded_name_beats_wildcard(self):
        self.assertRefused("nuclei", "-u", "https://mail.corp.acme.example", why="OUT SCOPE")

    def test_names_are_never_resolved(self):
        self.assertRefused("nxc", "smb", "dc01", why="never resolved")

    def test_hostname_with_netmask_refuses(self):
        self.assertRefused("nmap", "scanme.acme.example/24", why="without DNS")

    def test_lookalike_suffix_refuses(self):
        self.assertRefused("ffuf", "-u", "http://evilcorp.acme.example.attacker.example/FUZZ", "-w", "w.txt")
        self.assertRefused("ffuf", "-u", "http://xcorp.acme.example/FUZZ", "-w", "w.txt")


class TestToolArgv(GuardCase):
    def test_nmap_output_and_values_are_not_targets(self):
        self.assertAllowed("nmap", "-oA", "scans/acme.local", "--script", "smb-vuln*", "-D", "192.0.2.50",
                           "--dns-servers", "8.8.8.8", "10.10.1.1")

    def test_nmap_target_file(self):
        good = self.write("good.txt", "# hosts\n10.10.1.1\n10.10.2.0/24\napp.acme.example\n")
        bad = self.write("bad.txt", "10.10.1.1\n10.99.0.1\n")
        self.assertAllowed("nmap", "-iL", good)
        self.assertRefused("nmap", "-iL", bad, why="10.99.0.1")

    def test_target_file_must_be_regular_file(self):
        fifo = os.path.join(self.dir, "fifo")
        os.mkfifo(fifo)
        self.assertRefused("nmap", "-iL", fifo, why="not a regular file")
        self.assertRefused("nmap", "-iL", os.path.join(self.dir, "missing.txt"), why="not found")

    def test_nxc_creds_never_read_as_targets(self):
        self.assertAllowed("nxc", "smb", "10.10.1.5", "-u", "admin", "-p", "Summer.Spring", "-d", "acme.local")
        self.assertAllowed("netexec", "ldap", "10.10.1.5", "-u", "u", "-H", ":aad3b435b51404ee")

    def test_nxc_positional_target_file(self):
        f = self.write("hosts.lst", "10.10.1.5\n10.10.5.5\n")
        self.assertRefused("nxc", "smb", f, why="OUT SCOPE")

    def test_nxc_kdchost_is_a_target(self):
        self.assertRefused("nxc", "ldap", "10.10.1.5", "--kdcHost", "10.99.0.1")

    def test_ffuf_proxy_and_wordlist_ignored(self):
        self.assertAllowed("ffuf", "-u", "http://app.acme.example/FUZZ", "-w", "/usr/share/seclists/x.txt",
                           "-x", "http://127.0.0.1:8080", "-o", "out.json")

    def test_ffuf_vhost_fuzzing(self):
        p = self.write("vh.txt", "IN SCOPE : *.dev.acme.example 10.10.0.0/16\n")
        self.assertAllowed("ffuf", "-u", "http://10.10.1.5/", "-H", "Host: FUZZ.dev.acme.example", "-w", "w", scope=p)
        # *.corp.acme.example holds an exclusion (mail.) — fuzzing it could land there.
        self.assertRefused("ffuf", "-u", "http://10.10.1.5/", "-H", "Host: FUZZ.corp.acme.example", "-w", "w",
                           why="could reach OUT SCOPE")
        self.assertRefused("ffuf", "-u", "http://FUZZ.acme.example/", "-w", "w", why="needs *.acme.example")

    def test_ffuf_raw_request(self):
        good = self.write("req.txt", "GET /FUZZ HTTP/1.1\nHost: app.acme.example\n\n")
        bad = self.write("req2.txt", "GET / HTTP/1.1\nHost: www.other.example\n\n")
        self.assertAllowed("ffuf", "-request", good, "-w", "w")
        self.assertRefused("ffuf", "-request", bad, "-w", "w")

    def test_gobuster_modes(self):
        self.assertAllowed("gobuster", "dir", "-u", "http://app.acme.example", "-w", "w.txt")
        self.assertRefused("gobuster", "dns", "-d", "other.example", "-w", "w.txt")

    def test_nuclei_comma_lists_and_list_file(self):
        self.assertRefused("nuclei", "-u", "app.acme.example,other.example")
        f = self.write("urls.txt", "https://app.acme.example\nhttps://x.corp.acme.example:8443/\n")
        self.assertAllowed("nuclei", "-l", f, "-t", "http/cves/", "-o", "nuclei.txt")

    def test_stdin_targets(self):
        self.assertAllowed("nuclei", "-t", "cves/", stdin="app.acme.example\n10.10.1.5\n")
        self.assertRefused("nuclei", "-t", "cves/", stdin="app.acme.example\nevil.example\n", why="evil.example")
        self.assertRefused("httpx-toolkit", "-silent", stdin="10.11.0.1\n")

    def test_feroxbuster_stdin_only_with_flag(self):
        self.assertRefused("feroxbuster", "--stdin", stdin="https://other.example\n")
        self.assertAllowed("feroxbuster", "-u", "https://app.acme.example", stdin="ignored\n")

    def test_no_targets_is_allowed(self):
        self.assertAllowed("nmap", "--help")
        self.assertAllowed("nuclei", "-update-templates")

    def test_dangling_target_flag_refuses(self):
        self.assertRefused("ffuf", "-w", "w", "-u", why="missing its value")

    def test_flags_that_pick_their_own_targets_refuse(self):
        self.assertRefused("nmap", "-iR", "100", why="cannot check")
        self.assertRefused("nmap", "--resume", "old.nmap", why="cannot check")
        self.assertRefused("nuclei", "-uc", "-uq", "org:acme", why="cannot check")

    def test_unknown_tool_refuses(self):
        self.assertRefused("sqlmap", "-u", "http://app.acme.example")


class TestReviewFindings(GuardCase):
    """Each case is a fail-open path found in review of the first version."""

    def test_host_header_is_strict(self):
        p = self.write("hh.txt", "IN SCOPE : 10.10.0.0/16 app.acme.example\nOUT SCOPE : excluded\n")
        self.assertRefused("ffuf", "-u", "http://10.10.1.5/", "-H", "Host: excluded", "-w", "w", scope=p)
        self.assertRefused("ffuf", "-u", "http://10.10.1.5/", "-H", "Host: notes.txt", "-w", "w")

    def test_keyword_inside_a_label_refuses(self):
        self.assertRefused("ffuf", "-u", "http://preFUZZ.corp.acme.example/", "-w", "w", why="inside a hostname label")

    def test_custom_ffuf_keyword(self):
        p = self.write("kw.txt", "IN SCOPE : *.dev.acme.example\nOUT SCOPE : mail.dev.acme.example\n")
        self.assertRefused("ffuf", "-u", "http://SUB.dev.acme.example/", "-w", "subs.txt:SUB", scope=p,
                           why="could reach OUT SCOPE")
        self.assertRefused("ffuf", "-u", "http://xSUBx.dev.acme.example/", "-w=subs.txt:SUB", scope=p)

    def test_config_and_resume_files_refuse(self):
        self.assertRefused("masscan", "-c", "scan.conf", why="cannot check")
        self.assertRefused("masscan", "--conf=scan.conf", why="cannot check")
        self.assertRefused("ffuf", "-config", "old.toml", why="cannot check")
        self.assertRefused("feroxbuster", "--resume-from", "ferox.state", why="cannot check")
        self.assertRefused("nmap", "-iR1", why="cannot check")
        self.assertRefused("nmap", "-iR=5", why="cannot check")

    def test_scan_with_no_visible_target_refuses(self):
        # ffuf's default config could supply the URL; nothing on argv names one.
        self.assertRefused("ffuf", "-w", "words.txt", why="no target found")
        self.assertRefused("nmap", "-sV", why="no target found")
        self.assertAllowed("nuclei", "-update-templates", "-silent")
        self.assertAllowed("nxc", "smb")
        self.assertAllowed("gobuster", "--help")

    def test_nxc_credential_arity_and_aliases(self):
        self.assertAllowed("nxc", "smb", "10.10.1.5", "--password", "Secret.Example")
        self.assertAllowed("nxc", "smb", "10.10.1.5", "-p", "first", "Second.Secret")
        self.assertAllowed("nxc", "smb", "10.10.1.5", "-u", "a", "b", "-H", "aa:bb", "cc:dd")
        # nxc itself would read the IP as a password here — nothing left to check
        rc, err = self.check("nxc", "smb", "-p", "Second.Secret", "10.99.0.1")
        self.assertEqual(rc, 1)
        self.assertNotIn("Second.Secret", "\n".join(self.log_lines()))

    def test_bhce_collection_value(self):
        self.assertAllowed("nxc", "ldap", "10.10.1.5", "-u", "u", "-p", "p", "--bloodhound",
                           "--collection", "All", "--dns-server", "10.10.1.5")

    def test_nxc_roast_output_files_are_not_targets(self):
        # --asreproast / --kerberoasting take an OUTPUT FILE, never a target. An
        # in-scope run must not be refused because the filename follows the flag
        # (the Forest papercut), yet an out-of-scope DC must still fail closed.
        self.assertAllowed("nxc", "ldap", "10.10.1.5", "-u", "users.txt", "-p", "",
                           "--asreproast", "asrep.txt")
        self.assertAllowed("nxc", "ldap", "10.10.1.5", "-u", "u", "-p", "x",
                           "--kerberoasting", "spns.txt")
        self.assertRefused("nxc", "ldap", "10.99.0.1", "-u", "users.txt", "-p", "",
                           "--asreproast", "asrep.txt", why="not in IN SCOPE")

    def test_mislisted_boolean_cannot_swallow_target_flags(self):
        bad = self.write("bad.txt", "https://other.example\n")
        req = self.write("req.txt", "GET / HTTP/1.1\nHost: other.example\n")
        self.assertRefused("ffuf", "-sa", "-request", req, "-w", "w")
        self.assertRefused("nuclei", "-irr", "-l", bad)
        self.assertRefused("nuclei", "-sb", "-l", bad)
        self.assertRefused("httpx-toolkit", "-sr", "-l", bad)
        self.assertRefused("katana", "-tlsi", "-list", bad)

    def test_gobuster_r_is_mode_specific(self):
        self.assertRefused("gobuster", "dir", "-r", "--url=http://other.example", "-w", "w")
        self.assertRefused("gobuster", "dir", "-r", "-u", "http://other.example", "-w", "w")
        p = self.write("g.txt", "IN SCOPE : *.acme.example 10.10.0.0/16\n")
        self.assertAllowed("gobuster", "dns", "-d", "acme.example", "-r", "10.10.1.53", "-w", "w", scope=p)

    def test_gobuster_dns_suffix_is_fuzzed(self):
        p = self.write("g.txt", "IN SCOPE : acme.example *.acme.example\nOUT SCOPE : mail.acme.example\n")
        self.assertRefused("gobuster", "dns", "-d", "acme.example", "-w", "w", scope=p, why="could reach OUT SCOPE")
        p2 = self.write("g2.txt", "IN SCOPE : acme.example\n")
        self.assertRefused("gobuster", "dns", "-d", "acme.example", "-w", "w", scope=p2, why="needs *.acme.example")

    def test_absolute_form_raw_request(self):
        req = self.write("abs.txt", "GET http://other.example/FUZZ HTTP/1.1\nHost: app.acme.example\n")
        self.assertRefused("ffuf", "-request", req, "-w", "w", why="other.example")

    def test_single_dash_equals_values(self):
        self.assertRefused("ffuf", "-u=http://198.51.100.10/FUZZ", "-w", "w", why="not in IN SCOPE")
        self.assertRefused("nuclei", "-target=other.example")
        self.assertRefused("feroxbuster", "-uhttp://other.example")


class TestLogging(GuardCase):
    def test_refusal_logged_without_argv_secrets(self):
        self.assertRefused("nxc", "smb", "10.99.0.1", "-u", "admin", "-p", "S3cretPass!")
        lines = self.log_lines()
        self.assertEqual(len(lines), 1)
        self.assertIn("REFUSE", lines[0])
        self.assertIn("10.99.0.1", lines[0])
        self.assertNotIn("S3cretPass", lines[0])

    def test_allow_logged(self):
        self.assertAllowed("nmap", "10.10.1.1")
        self.assertIn("ALLOW", self.log_lines()[0])

    def test_unwritable_log_still_refuses(self):
        self.log = os.path.join(self.scope_path, "under-a-file.log")  # parent is a file
        rc, err = self.check("nmap", "10.99.0.1")
        self.assertEqual(rc, 1)
        self.assertIn("could not write log", err)


class TestSubcommands(GuardCase):
    def run_cmd(self, *args):
        out = io.StringIO()
        with redirect_stdout(out), redirect_stderr(io.StringIO()):
            rc = sg.main(["--scope", self.scope_path, *args])
        return rc, out.getvalue()

    def test_targets_subtracts_exclusions(self):
        rc, out = self.run_cmd("targets")
        self.assertEqual(rc, 0)
        self.assertNotIn("10.10.0.0/16", out)
        self.assertIn("10.10.4.0/24", out)
        self.assertIn("10.10.6.0/23", out)
        self.assertNotIn("10.10.5.0", out)
        self.assertNotIn("mail.corp.acme.example", out)

    def test_test_subcommand(self):
        rc, out = self.run_cmd("test", "10.10.1.1", "10.10.5.1")
        self.assertEqual(rc, 1)
        self.assertIn("IN    10.10.1.1", out)
        self.assertIn("OUT   10.10.5.1", out)


if __name__ == "__main__":
    unittest.main()
