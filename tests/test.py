import importlib.util, os, socket, subprocess, tempfile, time, unittest
import hashlib, json, sys
from unittest.mock import patch
from pathlib import Path
import yaml

script = Path(__file__).resolve().parents[1] / "install-warp-alpine.sh"
source = script.read_text().split("<<'WARP_PY'\n")[1].split("\nWARP_PY\n")[0]


class Test(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = r = Path(self.tmp.name)
        mod = r / "manager.py"
        mod.write_text(source)
        spec = importlib.util.spec_from_file_location("manager", mod)
        self.a = a = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(a)
        for field in ("B", "I", "Q", "W", "D", "L"):
            p = r / field
            setattr(a, field, p)
            p.mkdir()
        (a.Q / a.MARK).touch()

    def put(self, changes):
        for p, pair in changes.items():
            self.a.atomic(p, *pair)

    def test_new(self):
        a = self.a
        self.put(a.configs())
        self.assertFalse(a.configs())
        u = [a.inbound(a.load(a.conf(m)))["users"] for m in a.MODES]
        self.assertEqual(u[0], u[1])
        self.assertEqual(u[1], u[2])
        self.assertNotEqual(u[0], a.inbound(a.fresh())["users"])
        self.assertEqual(a.conf("direct").stat().st_mode & 511, 384)

    def test_repair(self):
        a = self.a
        self.put(a.configs())
        p = a.conf("socks")
        p.write_text(p.read_text().replace("1443", "20001") + "# keep\n")
        before = p.read_bytes()
        (a.Q / "last-mode").unlink()
        a.conf("direct").unlink()
        a.conf("hybrid").unlink()
        self.put(a.configs())
        self.assertEqual(a.mode(), "socks")
        self.assertEqual(p.read_bytes(), before)
        self.assertIn("20001", a.conf("direct").read_text())

    def test_updates(self):
        a = self.a
        self.put(a.configs())
        pw = 'a:# "q" ' + ("x" * 20)
        self.put(a.update("passwd", ("person", pw)))
        self.put(a.update("level", "info"))
        for name, count in [("small", 400), ("balanced", 500), ("fast", 1000)]:
            self.put(a.update("profile", name))
            for m in a.MODES:
                c = a.load(a.conf(m))
                ib = a.inbound(c)
                self.assertEqual(c["log-level"], "info")
                self.assertEqual(ib["users"][0]["password"], pw)
                self.assertEqual(ib["max-concurrent-bidi-streams"], count)
        with self.assertRaises(SystemExit):
            a.update("profile", "unknown")

    def test_guard(self):
        a = self.a
        (a.Q / a.MARK).unlink()
        self.assertFalse(a.guard(a.SQ, True))
        (a.Q / "foreign").touch()
        self.assertFalse(a.guard(a.SQ, True))
        a.conf("direct").symlink_to(a.Q / "foreign")
        with self.assertRaises(SystemExit):
            a.guard(a.SQ, True)

    def test_cross_service_direct_overwrite(self):
        a = self.a
        (a.Q / a.MARK).unlink()
        (a.B / a.SQ).write_bytes(b'unknown')
        with patch.object(a, "out", return_value="shadowquic 0.5.2"):
            a.guard(a.WG, True)
            self.assertFalse(a.guard(a.SQ, True))
        self.assertFalse((a.W / a.MARK).exists())

    def test_unknown_and_symlink(self):
        a = self.a
        (a.Q / a.MARK).unlink()
        (a.Q / ".unrelated").touch()
        self.assertFalse(a.guard(a.SQ, True))
        a.conf("direct").symlink_to(a.Q / ".unrelated")
        with self.assertRaises(SystemExit):
            a.guard(a.SQ, True)
        self.assertFalse((a.Q / a.MARK).exists())

    def test_default_password_migration(self):
        a = self.a
        c = a.fresh()
        a.inbound(c)['users'] = [dict(username='user1', password='changeme')]
        a.atomic(a.conf('direct'), a.encode(c))
        self.put(a.configs())
        users = [a.inbound(a.load(a.conf(m)))['users'][0] for m in a.MODES]
        self.assertEqual(users, [users[0]] * 3)
        self.assertNotEqual(users[0]['password'], 'changeme')
        self.assertFalse(a.configs())

    def test_old_release_backup_and_retry(self):
        a = self.a
        (a.Q / a.MARK).unlink()
        exe, svc = a.B / a.SQ, a.I / a.SQ
        exe.write_bytes(b'old')
        svc.write_text(a.MANAGED)
        a.SQ_OLD = a.digest(exe)
        new = self.root / 'candidate'
        new.write_bytes(b'new')
        a.SQ_SHA = a.digest(new)
        with patch.dict(os.environ, {"SHADOWQUIC_VERSION": "0.5.2"}), patch.object(a, 'rc', return_value=True), patch.object(a, 'ready', side_effect=[False, True, True]), patch.object(a, 'out', side_effect=lambda *args: 'shadowquic ' + os.environ.get("SHADOWQUIC_VERSION", "0.5.2")), patch.object(a, 'run'), patch.object(a, 'fetch', side_effect=lambda u,p,h: p.write_bytes(new.read_bytes())):
            tmp = self.root / 'stage'
            tmp.mkdir()
            with self.assertRaises(SystemExit):
                a.install(a.SQ, tmp)
            self.assertEqual(exe.read_bytes(), b'old')
            self.assertFalse((a.Q / a.MARK).exists())
            a.install(a.SQ, tmp)
            self.assertEqual(exe.read_bytes(), b'new')
            self.assertFalse(list(a.D.glob('adopt-*')))

    def test_all_twice(self):
        a = self.a
        (a.Q / a.MARK).unlink()
        a.Q.rmdir()
        a.W.rmdir()
        import hashlib
        a.WARP_SHA = a.SQ_SHA = hashlib.sha256(b'fixture').hexdigest()
        def run(*args, **kw):
            if '-reg' in args:
                (kw['cwd'] / 'reg.json').write_text('{"id":"fixture"}')
            if '-V' in args:
                return subprocess.CompletedProcess(args, 0, 'shadowquic 0.5.2\n', '')
            return subprocess.CompletedProcess(args, 0, '', '')
        def out(*args):
            return 'shadowquic ' + os.environ.get("SHADOWQUIC_VERSION", "0.5.2") if '-V' in args else ''
        with patch.object(a.os, 'geteuid', return_value=0), patch.dict(os.environ), patch.object(a, 'latest_shadowquic', return_value=("0.5.2", a.SQ_SHA)), patch.object(a, 'rc', return_value=True), patch.object(a, 'ready', return_value=True), patch.object(a, 'check_proxy'), patch.object(a, 'out', side_effect=out), patch.object(a, 'run', side_effect=run), patch.object(a, 'fetch', side_effect=lambda u,p,h: p.write_bytes(b'fixture')) as fetch:
            a.main('all')
            before = [a.conf(m).read_bytes() for m in a.MODES]
            os.environ.pop("SHADOWQUIC_VERSION", None)
            a.main('all')
            self.assertEqual(fetch.call_count, 2)
            self.assertEqual(before, [a.conf(m).read_bytes() for m in a.MODES])
            for root in [a.W, a.Q]:
                self.assertTrue((root / a.MARK).exists())

    def test_prepare_failure_stops_both(self):
        a = self.a
        (a.Q / a.MARK).unlink()
        with patch.object(a.os, 'geteuid', return_value=0), patch.dict(os.environ), patch.object(a, 'prepare', side_effect=[({}, False), SystemExit(5)]), patch.object(a, 'transact') as commit:
            with self.assertRaises(SystemExit):
                a.main('all')
            commit.assert_not_called()
        for root in [a.W, a.Q]:
            self.assertFalse((root / a.MARK).exists())

    def test_ip_fallback(self):
        a = self.a
        with patch.object(a, 'proxy', side_effect=['bad', '192.0.2.1']):
            self.assertEqual(a.check_proxy(), '192.0.2.1')

    def test_custom_release(self):
        a = self.a
        (a.Q / a.MARK).unlink()
        exe = a.B / a.SQ
        exe.write_bytes(b'custom')
        with patch.dict(os.environ, SHADOWQUIC_VERSION='v0.4.16', SHADOWQUIC_SHA256=a.digest(exe)):
            a.guard(a.SQ, True)

    def test_rollback(self):
        a = self.a
        self.put(a.configs())
        (a.I / a.SQ).write_text(a.MANAGED)
        binary = a.B / a.SQ
        binary.write_text("previous")
        new = self.root / "new"
        new.write_text("candidate")
        with patch.object(a, "rc", return_value=True), patch.object(a, "check_proxy"), patch.object(
            a, "ready", side_effect=[False, True]
        ) as wait:
            with self.assertRaises(SystemExit):
                a.transact(
                    a.SQ, {a.Q / "last-mode": ("hybrid\n", 384), binary: (new, 493)}, "hybrid"
                )
            self.assertEqual(wait.call_count, 2)
            self.assertEqual(a.mode(), "direct")
            self.assertEqual(binary.read_text(), "previous")

    def test_latest_release_metadata(self):
        a = self.a
        payload = {"tag_name": "v0.4.16", "assets": [{"name": a.ASSET, "digest": "sha256:" + "a" * 64}]}
        class Response:
            def __enter__(self): return self
            def __exit__(self, *args): return False
            def read(self, n=-1): return json.dumps(payload).encode()
        with patch.object(a.urllib.request, "build_opener") as bo:
            bo.return_value.open.return_value = Response()
            self.assertEqual(a.latest_shadowquic(), ("0.4.16", "a" * 64))
            args, kwargs = bo.return_value.open.call_args
            self.assertEqual(args[0].full_url, "https://api.github.com/repos/spongebob888/shadowquic/releases/latest")

    def test_update_check_reports_latest(self):
        a = self.a
        (a.B / a.SQ).write_text("fixture")
        with patch.object(a, "latest_shadowquic", return_value=("0.4.16", "a" * 64)), \
             patch.object(a, "current_shadowquic", return_value="0.4.15"):
            from contextlib import redirect_stdout
            import io
            output = io.StringIO()
            with redirect_stdout(output):
                a.main("switch", "check-update")
            self.assertIn("0.4.16", output.getvalue())
            self.assertIn("有可用更新", output.getvalue())

    def test_update_when_not_installed_and_invalid_metadata(self):
        a = self.a
        from contextlib import redirect_stdout
        import io
        output = io.StringIO()
        with patch.object(a, "latest_shadowquic", return_value=("0.4.16", "a" * 64)), \
             patch.object(a, "current_shadowquic", return_value=None), redirect_stdout(output):
            a.main("switch", "check-update")
        self.assertIn("尚未安装", output.getvalue())
        self.assertIn("0.4.16", output.getvalue())
        for payload in (
            [1, 2],
            {"tag_name": "v0.4.14", "assets": [{"name": a.ASSET, "digest": "sha256:" + "a" * 64}]},
            {"tag_name": "v1.0.0", "assets": "bad"},
            {"tag_name": "v0.4.16", "assets": "bad"},
            {"tag_name": "v0.4.16", "assets": [{"name": a.ASSET, "digest": "md5:abc"}]},
        ):
            class R:
                def __enter__(self): return self
                def __exit__(self, *args): return False
                def read(self, n=-1): return json.dumps(payload).encode()
            with patch.object(a.urllib.request, "build_opener") as bo:
                bo.return_value.open.return_value = R()
                with self.assertRaises(SystemExit) as err:
                    a.latest_shadowquic()
                self.assertEqual(err.exception.code, 5)
        handler = a._HttpsOnlyRedirect()
        with self.assertRaises(a.urllib.error.URLError):
            handler.redirect_request(None, None, 302, "Found", {}, "http://evil.example/x")

    def test_update_confirm_and_cancel(self):
        a = self.a
        with patch.dict(os.environ, {}, clear=False) as env:
            env.pop("SHADOWQUIC_VERSION", None)
            env.pop("SHADOWQUIC_SHA256", None)
            self._run_update_confirm_and_cancel(a)

    def _run_update_confirm_and_cancel(self, a):
        with patch.object(a, "latest_shadowquic", return_value=("0.5.2", "b" * 64)), \
             patch.object(a, "current_shadowquic", return_value="0.5.2"), \
             patch.object(a, "prepare") as prep:
            a.update_shadowquic()
            prep.assert_not_called()
            self.assertNotIn("SHADOWQUIC_VERSION", os.environ)
        with patch.object(a, "latest_shadowquic", return_value=("0.5.2", "b" * 64)), \
             patch.object(a, "current_shadowquic", return_value="0.4.15"), \
             patch.object(a, "prepare", return_value=({}, False)) as prep, \
             patch.object(a, "check_space"), patch.object(a, "install") as inst:
            a.update_shadowquic()
            prep.assert_called_once()
            inst.assert_called_once()
            self.assertNotIn("SHADOWQUIC_VERSION", os.environ)
            self.assertNotIn("SHADOWQUIC_SHA256", os.environ)

    def test_overwrite_never_downgrades_and_auto_updates(self):
        import contextlib, io
        a = self.a
        self.put(a.configs())
        (a.Q / "last-mode").write_text("direct\n")
        self.put(a.service(a.SQ))
        (a.B / a.SQ).write_bytes(b'existing')
        with patch.dict(os.environ, {}, clear=False) as env, \
             patch.object(a, "rc", return_value=True), \
             patch.object(a, "out", side_effect=lambda *args: "shadowquic " + os.environ.get("SHADOWQUIC_VERSION", "0.4.15") if "-V" in args else ""):
            env.pop("SHADOWQUIC_VERSION", None)
            env.pop("SHADOWQUIC_SHA256", None)

            # 1) Local newer than upstream (0.4.16 vs 0.4.16): keep local, no download
            with patch.object(a, "current_shadowquic", return_value="0.4.16"), \
                 patch.object(a, "latest_shadowquic", return_value=("0.4.16", "c" * 64)), \
                 patch.object(a, "fetch") as f:
                with contextlib.redirect_stdout(io.StringIO()):
                    changes = a.prepare(a.SQ, self.root)[0]
                self.assertNotIn(a.B / a.SQ, changes)
                f.assert_not_called()

            # 2) Local older than upstream (0.4.15 -> 0.4.16): auto update with digest
            def fake_fetch(url, target, sha):
                self.assertIn("v0.4.16", url)
                self.assertEqual(sha, "d" * 64)
                target.write_bytes(b'new-016')
            with patch.object(a, "current_shadowquic", return_value="0.4.15"), \
                 patch.object(a, "latest_shadowquic", return_value=("0.4.16", "d" * 64)), \
                 patch.object(a, "fetch", side_effect=fake_fetch):
                env.pop("SHADOWQUIC_VERSION", None)
                env.pop("SHADOWQUIC_SHA256", None)
                with contextlib.redirect_stdout(io.StringIO()):
                    changes = a.prepare(a.SQ, self.root)[0]
                self.assertIn(a.B / a.SQ, changes)

            # 3) API failure with working local binary: keep local, do not fail install
            with patch.object(a, "current_shadowquic", return_value="0.4.16"), \
                 patch.object(a, "latest_shadowquic", side_effect=SystemExit(5)), \
                 patch.object(a, "fetch") as f:
                env.pop("SHADOWQUIC_VERSION", None)
                env.pop("SHADOWQUIC_SHA256", None)
                with contextlib.redirect_stdout(io.StringIO()):
                    changes = a.prepare(a.SQ, self.root)[0]
                self.assertNotIn(a.B / a.SQ, changes)
                f.assert_not_called()

            # 4) Explicit version >= 0.4.15 honored with auto official SHA (rollback supported)
            env["SHADOWQUIC_VERSION"] = "0.4.15"
            env.pop("SHADOWQUIC_SHA256", None)
            with patch.object(a, "fetch") as f:
                f.side_effect = lambda u, p, h: p.write_bytes(b'rollback-015')
                with contextlib.redirect_stdout(io.StringIO()):
                    changes = a.prepare(a.SQ, self.root)[0]
                self.assertIn(a.B / a.SQ, changes)

    def test_shadowquic_version_switch_any_semver(self):
        a = self.a
        self.put(a.configs())
        # norm_sq_ver accepts >=0.4.15 any series, rejects below or malformed
        self.assertEqual(a.norm_sq_ver("v0.4.15"), "0.4.15")
        self.assertEqual(a.norm_sq_ver("0.5.2"), "0.5.2")
        self.assertEqual(a.norm_sq_ver("1.2.3"), "1.2.3")
        for bad in ("0.4.14", "0.3.99", "0.4", "1.2", "abc", "v0.4.15-rc1"):
            with self.assertRaises(SystemExit) as err:
                a.norm_sq_ver(bad)
            self.assertEqual(err.exception.code, 2)

        # Latest supports 0.5.x / 1.x tags (no 0.4.x upper restriction)
        payload = {"tag_name": "v0.5.2", "assets": [{"name": a.ASSET, "digest": "sha256:" + "c" * 64}]}
        class R:
            def __enter__(self): return self
            def __exit__(self, *args): return False
            def read(self, n=-1): return json.dumps(payload).encode()
        with patch.object(a.urllib.request, "build_opener") as bo:
            bo.return_value.open.return_value = R()
            self.assertEqual(a.latest_shadowquic(), ("0.5.2", "c" * 64))

        # Explicit version fetches matching tag release and auto digest without SHADOWQUIC_SHA256
        with patch.object(a, "sq_release_sha", return_value="d" * 64) as sr, \
             patch.object(a, "current_shadowquic", side_effect=["0.5.2", "0.4.15", "0.5.2"]), \
             patch.object(a, "prepare", return_value=({}, False)) as prep, \
             patch.object(a, "check_space"), patch.object(a, "install") as inst, \
             patch.dict(os.environ, {}, clear=False) as env:
            env.pop("SHADOWQUIC_VERSION", None)
            env["SHADOWQUIC_SHA256"] = "f" * 64  # stale env must not override explicit version auto lookup
            a.update_shadowquic("v0.4.15")
            self.assertNotIn("SHADOWQUIC_SHA256", os.environ)
            self.assertNotIn("SHADOWQUIC_VERSION", os.environ)
            # 0.5.2 uses pinned built-in SQ_SHA; 0.4.15 also pinned, non-pinned tags call sq_release_sha
            a.update_shadowquic("0.5.2")
            a.update_shadowquic("0.5.3")
            sr.assert_called_once_with("0.5.3")
            sr.reset_mock()
            self.assertEqual(prep.call_count, 3)
            self.assertEqual(inst.call_count, 3)
            # After prepare/install, env must be cleaned so next run is unaffected
            self.assertNotIn("SHADOWQUIC_VERSION", os.environ)

    def test_default_version_and_fec(self):
        a = self.a
        with patch.dict(os.environ, {}, clear=False) as env:
            env.pop("SHADOWQUIC_VERSION", None)
            env.pop("SHADOWQUIC_SHA256", None)
            self.assertEqual(a.release(a.SQ)[1], a.SQ_SHA)
            self.assertEqual(a.norm_sq_ver(os.getenv("SHADOWQUIC_VERSION", a.SQ_DEFAULT)), "0.5.2")
        self.put(a.configs())
        ib = a.inbound(a.load(a.conf("direct")))
        self.assertEqual(ib["fec"], a.default_fec())
        # Default fresh configs pass on >=0.5.0 without changes
        self.assertFalse(a.configs())

    def test_fec_switch_and_downgrade_strip_restore(self):
        a = self.a
        self.put(a.configs())
        (a.Q / "last-mode").write_text("direct\n")
        for m in a.MODES:
            self.assertIn("fec", a.inbound(a.load(a.conf(m))))
        # Turn FEC off then on
        self.put(a.update("fec", "off"))
        for m in a.MODES:
            self.assertNotIn("fec", a.inbound(a.load(a.conf(m))))
        self.assertTrue(a._read_fec_state().get("inbound"))
        self.put(a.update("fec", "on"))
        for m in a.MODES:
            self.assertIn("fec", a.inbound(a.load(a.conf(m))))
        self.assertFalse(a._read_fec_state())

        # Downgrade to 0.4.15 via update_shadowquic -> fec stripped from all 3 configs
        def fake_install_down(s, tmp, plan, saved=None):
            self.put(plan[0])
        with patch.object(a, "current_shadowquic", return_value="0.5.2"), \
             patch.object(a, "sq_release_sha_for", return_value="a" * 64), \
             patch.object(a, "sq_binary_plan", return_value={}), \
             patch.object(a, "service", return_value={}), \
             patch.object(a, "guard"), patch.object(a, "check_space"), \
             patch.object(a, "out", return_value=""), patch.object(a, "rc", return_value=True), \
             patch.object(a, "install", side_effect=fake_install_down):
            a.update_shadowquic("0.4.15")
        for m in a.MODES:
            self.assertNotIn("fec", a.inbound(a.load(a.conf(m))))
        self.assertTrue(a._read_fec_state().get("inbound"))

        # Upgrade back to 0.5.2 via update_shadowquic -> saved fec restored
        def fake_install_up(s, tmp, plan, saved=None):
            self.put(plan[0])
        with patch.object(a, "current_shadowquic", return_value="0.4.15"), \
             patch.object(a, "sq_release_sha_for", return_value="b" * 64), \
             patch.object(a, "sq_binary_plan", return_value={}), \
             patch.object(a, "service", return_value={}), \
             patch.object(a, "guard"), patch.object(a, "check_space"), \
             patch.object(a, "out", return_value=""), patch.object(a, "rc", return_value=True), \
             patch.object(a, "install", side_effect=fake_install_up):
            a.update_shadowquic("0.5.2")
        for m in a.MODES:
            self.assertEqual(a.inbound(a.load(a.conf(m)))["fec"], a.default_fec())
        self.assertFalse(a._read_fec_state())

    def test_fec_rejected_on_pre_05(self):
        a = self.a
        self.put(a.configs())
        with patch.object(a, "current_shadowquic", return_value="0.4.15"):
            with self.assertRaises(SystemExit) as err:
                a.update("fec", "on")
            self.assertEqual(err.exception.code, 2)

    def test_switch_update_cli_version_arg(self):
        a = self.a
        with patch.object(a.os, "geteuid", return_value=0), patch.dict(os.environ), \
             patch.object(a, "guard"), patch.object(a, "update_shadowquic") as upd:
            a.main("switch", "update", "0.4.15")
            upd.assert_called_once_with("0.4.15")
            upd.reset_mock()
            a.main("switch", "update")
            upd.assert_called_once_with(None)
            with self.assertRaises(SystemExit):
                a.main("switch", "update", "0.4.15", "extra")

    def test_quic_positional_version_env(self):
        a = self.a
        with patch.object(a.os, "geteuid", return_value=0), patch.dict(os.environ, {}, clear=False) as env:
            env.pop("SHADOWQUIC_VERSION", None)
            with patch.object(a, "guard"), patch.object(a, "prepare", return_value=({}, False)) as prep, \
                 patch.object(a, "check_space"), patch.object(a, "install"):
                a.main("quic", "0.5.2")
                self.assertEqual(env.get("SHADOWQUIC_VERSION"), "0.5.2")
                prep.assert_called_once()
            with self.assertRaises(SystemExit) as err:
                a.main("quic", "0.4.14")
            self.assertEqual(err.exception.code, 2)

    def test_legacy_cron_cleanup_shell(self):
        script_text = script.read_text()
        self.assertIn("awk '/^[[:space:]]*#/ || !/warp-keepalive", script_text)
        cron = self.root / "cron.txt"
        cron.write_text(
            "# comment warp-keepalive.sh must stay\n"
            "0 * * * * /usr/bin/true\n"
            "* * * * * /bin/sh /usr/local/bin/warp-keepalive.sh\n"
            "  # indented warp-keepalive.sh comment\n"
        )
        import re as _re
        m = _re.search('awk ' + chr(39) + '([^' + chr(39) + ']+)' + chr(39), script_text)
        self.assertIsNotNone(m)
        r = subprocess.run(["awk", m.group(1), str(cron)], capture_output=True, text=True, check=True)
        self.assertNotIn("/bin/sh /usr/local/bin", r.stdout)
        self.assertIn("# comment warp-keepalive.sh must stay", r.stdout)
        self.assertIn("  # indented warp-keepalive.sh comment", r.stdout)
        self.assertIn("/usr/bin/true", r.stdout)

    def test_hash(self):
        a = self.a
        p = self.root / "download"
        p.write_bytes(b"bad")
        with patch.object(a, "run"):
            with self.assertRaises(SystemExit):
                a.fetch("unused", p, "0" * 64)

    def test_readme_installer(self):
        import hashlib
        import shlex
        readme = (script.parent / 'README.md').read_text()
        expected = hashlib.sha256(script.read_bytes()).hexdigest()
        url = 'https://raw.githubusercontent.com/zhangweixy666/warp-/main/install-warp-alpine.sh'
        # Check the exact documented pipeline before running only its sandboxed copy.
        line = '''(set -e; cd /root; f=$(mktemp ./warp.XXXXXX); trap 'rm -f "$f"' EXIT; wget -T 30 -O "$f" URL; echo "SHA  $f" | sha256sum -c -; sh -n "$f"; mv -f "$f" install-warp-alpine.sh; sh ./install-warp-alpine.sh all)'''
        line = line.replace('URL', url).replace('SHA', expected)
        self.assertEqual([s for s in readme.splitlines() if 'wget ' in s], [line],
                         'Update the README command and SHA-256 together with the installer')
        good = b'#!/bin/sh\necho "$1" > sample-ran\n'
        bad = b'#!/bin/sh\nif then;fi\n'
        for name, content, code in [('interrupt',good[:8],1), ('bad-hash',b'wrong',0),
                                    ('bad-syntax',bad,0), ('ok',good,0)]:
            with self.subTest(name=name):
                root = self.root / name
                root.mkdir()
                (root / 'sample').write_bytes(content)
                dst = root / script.name
                dst.write_bytes(b'keep')
                fixture = bad if name == 'bad-syntax' else good
                cmd = line.replace('cd /root', 'cd ' + shlex.quote(str(root)))
                cmd = cmd.replace(expected, hashlib.sha256(fixture).hexdigest())
                cmd = 'wget() { cat sample > "$4"; return ' + str(code) + '; }; ' + cmd
                result = subprocess.run(['sh', '-c', cmd], cwd=root, capture_output=True, timeout=5)
                self.assertEqual(result.returncode == 0, name == 'ok', result.stderr)
                self.assertEqual(dst.read_bytes(), good if name == 'ok' else b'keep')
                self.assertFalse(list(root.glob('warp.*')))
                ran = root / 'sample-ran'
                if name == 'ok':
                    self.assertEqual(ran.read_text(), 'all\n')
                else:
                    self.assertFalse(ran.exists())

    def test_bootstrap_no_empty_version_arg(self):
        # Simulate the exact shell invocation lines with 1 arg vs 2 args.
        s = script.read_text()
        self.assertIn('SQ_TARGET_VER="${2:-}"', s)
        self.assertIn('python3 -I "$TMPDIR/manager.py" "$ACTION" "$SQ_TARGET_VER"', s)
        snippet = 'ORIG_ARGC="$#"; SQ_TARGET_VER="${2:-}"; set -- python3 py3-yaml; if [ "$ORIG_ARGC" -ge 2 ] && [ -n "$SQ_TARGET_VER" ]; then printf "[%s]" "$SQ_TARGET_VER"; else printf "none"; fi'
        r1 = subprocess.run(['sh', '-c', snippet, 'script.sh', 'quic'], capture_output=True, text=True, check=True)
        self.assertEqual(r1.stdout, 'none')
        r2 = subprocess.run(['sh', '-c', snippet, 'script.sh', 'quic', '0.5.2'], capture_output=True, text=True, check=True)
        self.assertEqual(r2.stdout, '[0.5.2]')

    def test_shell(self):
        a = self.a
        subprocess.run(["sh", "-n", script], check=True)
        for s in (a.SQ, a.WG):
            for p, (data, perm) in a.service(s).items():
                if perm == 493:
                    subprocess.run(["sh", "-n"], input=data, text=True, check=True)

    @unittest.skipUnless(os.getenv("SQ_TEST_BIN"), "optional verified binary")
    def test_real(self):
        a = self.a
        self.put(a.configs())
        exe = Path(os.environ["SQ_TEST_BIN"]).resolve()
        print(subprocess.check_output([exe, "-V"], text=True).strip())
        for m in a.MODES:
            p = a.conf(m)
            c = a.load(p)
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
                sock.bind(("127.0.0.1", 0))
                addr = sock.getsockname()
            a.inbound(c)["bind-addr"] = "127.0.0.1:" + str(addr[1])
            p.write_text(a.encode(c))
            with subprocess.Popen(
                [exe, "-c", p], cwd=self.root, stdout=subprocess.PIPE, stderr=subprocess.STDOUT
            ) as proc:
                try:
                    time.sleep(1.3)
                    if proc.poll() is not None:
                        self.fail(proc.stdout.read().decode(errors="replace")[:800])
                    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as test:
                        with self.assertRaises(OSError) as caught:
                            test.bind(addr)
                        self.assertEqual(caught.exception.errno, 98)
                    print("bound", m, addr)
                finally:
                    proc.terminate()
                    proc.wait(timeout=5)
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as test:
                test.bind(addr)

    @unittest.skipUnless(os.getenv("SQ_TEST_BIN"), "optional verified binary")
    def test_hybrid_routing(self):
        import contextlib, threading, struct

        a = self.a
        self.put(a.configs())
        exe = Path(os.environ["SQ_TEST_BIN"]).resolve()
        with contextlib.ExitStack() as stack:

            def bind(kind):
                s = stack.enter_context(socket.socket(socket.AF_INET, kind))
                s.settimeout(10)
                s.bind(("127.0.0.1", 0))
                return s

            def port(s):
                return s.getsockname()[1]

            def free(kind):
                s = bind(kind)
                p = port(s)
                s.close()
                return p

            def rec(s, n):
                data = b""
                while len(data) < n:
                    part = s.recv(n - len(data))
                    self.assertTrue(part)
                    data += part
                return data

            def start(p, c):
                p.write_text(yaml.safe_dump(c))
                proc = subprocess.Popen(
                    [exe, "-c", p],
                    cwd=self.root,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )

                def stop():
                    proc.terminate()
                    proc.wait(timeout=5)

                stack.callback(stop)
                time.sleep(1)
                self.assertIsNone(proc.poll())

            def connect(cmd, p):
                s = stack.enter_context(socket.create_connection(("127.0.0.1", cp), timeout=8))
                s.sendall(b"\x05\x01\x00")
                self.assertEqual(rec(s, 2), b"\x05\x00")
                s.sendall(bytes([5, cmd, 0, 1, 127, 0, 0, 1]) + struct.pack("!H", p))
                h = rec(s, 4)
                self.assertEqual(h[:2], b"\x05\x00")
                rec(s, 4 if h[3] == 1 else 16)
                return s, struct.unpack("!H", rec(s, 2))[0]

            tcp, udp = socket.SOCK_STREAM, socket.SOCK_DGRAM
            upstream = bind(tcp)
            upstream.listen()
            echo = bind(udp)
            cp = free(tcp)
            sp = free(udp)
            p = a.conf("hybrid")
            cfg = a.load(p)
            ib = a.inbound(cfg)
            ib["bind-addr"] = f"127.0.0.1:{sp}"
            cfg["outbounds"][0]["addr"] = f"127.0.0.1:{port(upstream)}"
            start(p, cfg)
            start(
                self.root / "client.yaml",
                {
                    "inbounds": [{"tag": "local", "type": "socks", "bind-addr": f"127.0.0.1:{cp}"}],
                    "outbounds": [
                        dict(
                            ib["users"][0],
                            type="shadowquic",
                            tag="remote",
                            addr=f"127.0.0.1:{sp}",
                            **{"server-name": ib["server-name"], "over-stream": False},
                        )
                    ],
                },
            )
            seen = []

            def mock():
                with upstream.accept()[0] as conn:
                    conn.settimeout(8)
                    rec(conn, rec(conn, 2)[1])
                    conn.sendall(b"\x05\x00")
                    req = rec(conn, 10)
                    seen.append(req[1])
                    conn.sendall(b"\x05\x00" + req[2:])
                    conn.sendall(b"via-socks:" + rec(conn, 4))
                    conn.recv(1)

            th = threading.Thread(target=mock, daemon=True)
            th.start()
            s, _ = connect(1, 8234)
            s.sendall(b"ping")
            self.assertEqual(rec(s, 14), b"via-socks:ping")
            s.close()
            th.join(2)
            self.assertEqual(seen, [1])
            upstream.close()
            ctrl, relay = connect(3, 0)
            u = bind(udp)
            u.sendto(
                bytes([0, 0, 0, 1, 127, 0, 0, 1]) + struct.pack("!H", port(echo)) + b"direct-udp",
                ("127.0.0.1", relay),
            )
            payload, src = echo.recvfrom(1024)
            self.assertEqual(payload, b"direct-udp")
            echo.sendto(payload, src)
            self.assertTrue(u.recv(1024).endswith(payload))

    def test_preflight(self):
        a = self.a
        self.put(a.configs())
        (a.I / a.SQ).write_text(a.MANAGED)
        with patch.object(a, "rc", return_value=True) as rc, patch.object(
            a, "check_proxy", side_effect=SystemExit(4)
        ):
            with self.assertRaises(SystemExit):
                a.manage(a.SQ, ["hybrid"])
            self.assertNotIn("stop", [v.args[1] for v in rc.call_args_list])
            self.assertEqual(a.mode(), "direct")

    def test_first_failure(self):
        a = self.a
        (a.Q / a.MARK).unlink()
        a.Q.rmdir()
        with patch.object(a, "rc", return_value=False), patch.object(
            a, "out", side_effect=lambda *args: "shadowquic " + os.environ.get("SHADOWQUIC_VERSION", "0.5.2")
        ), patch.object(a, "run"):
            with self.assertRaises(SystemExit):
                a.transact(a.SQ, {**a.configs(), a.Q / a.MARK: (a.MANAGED, 384)}, enable=True)
        a.guard(a.SQ, True)
        self.assertFalse(a.Q.exists())

    def test_retention(self):
        a = self.a
        self.put(a.configs())
        with patch.object(a, "rc", return_value=True), patch.object(a, "ready", return_value=True):
            for x in range(5):
                a.transact(a.SQ, a.update("level", "warn"))
        self.assertEqual(len(list((a.D / "config").glob("shadowquic-*"))), 3)

    def test_migration_entrypoint_removed(self):
        self.assertNotIn("migrate-warp", source)

    def test_build(self):
        subprocess.run([sys.executable, script.parent / 'build.py', '--check'], check=True)

    def fixture(self):
        a = self.a
        a.SQ_SHA = a.WARP_SHA = hashlib.sha256(b'fixture').hexdigest()
        def run(*args, **kw):
            if '-reg' in args:
                (kw['cwd'] / 'reg.json').write_text('{"id":"new"}')
        def out(*args):
            return 'shadowquic ' + os.environ.get("SHADOWQUIC_VERSION", "0.5.2") if '-V' in args else ''
        for obj in [patch.dict(os.environ, WARP_FORCE_KEEP_REG='0'), patch.object(a.os, 'geteuid', return_value=0),
                    patch.object(a, 'rc', return_value=True), patch.object(a, 'ready', return_value=True),
                    patch.object(a, 'check_proxy'), patch.object(a, 'out', side_effect=out),
                    patch.object(a, 'run', side_effect=run),
                    patch.object(a, 'fetch', side_effect=lambda u,p,h: p.write_bytes(b'fixture'))]:
            obj.start()
            self.addCleanup(obj.stop)
        (a.W / a.MARK).touch()
        (a.W / 'reg.json').write_text('{"id":"old"}')
        self.put(a.configs())
        (a.Q / 'last-mode').write_text('hybrid\n')
        for s in (a.WG, a.SQ):
            self.put(a.service(s))

    def tree(self, root):
        return {p: (p.read_bytes(), p.stat().st_ino) for p in root.rglob('*') if p.is_file()}

    def test_force_warp_only(self):
        self.fixture()
        a = self.a
        old = self.tree(a.Q)
        a.main('force-warp')
        self.assertEqual(old, self.tree(a.Q))
        self.assertEqual(json.loads((a.W / 'reg.json').read_text())['id'], 'new')
        self.assertTrue((a.B / 'warp').is_file())
        self.assertNotIn(a.SQ, [call.args[0] for call in a.rc.call_args_list])

    def test_force_quic_only_twice(self):
        self.fixture()
        a = self.a
        (a.Q / 'notes').write_text('keep')
        old = self.tree(a.W)
        for _ in range(2):
            a.main('force-quic')
            self.assertEqual(old, self.tree(a.W))
            self.assertEqual(a.mode(), 'direct')
            self.assertEqual((a.Q / 'notes').read_text(), 'keep')
            users = [a.inbound(a.load(a.conf(m)))['users'] for m in a.MODES]
            self.assertEqual(users, [users[0]] * 3)
        self.assertNotIn(a.WG, [call.args[0] for call in a.rc.call_args_list])
        self.assertEqual(a.fetch.call_count, 2)

    def test_force_keep_registration(self):
        self.fixture()
        a = self.a
        old = (a.W / 'reg.json').read_bytes()
        os.environ['WARP_FORCE_KEEP_REG'] = '1'
        a.main('force')
        self.assertEqual((a.W / 'reg.json').read_bytes(), old)
        self.assertFalse(any('-reg' in call.args for call in a.run.call_args_list))

    def test_force_download_and_digest_failure(self):
        self.fixture()
        a = self.a
        old = self.tree(a.Q), self.tree(a.W)
        for error in (subprocess.CalledProcessError(1, 'curl'), SystemExit(5)):
            a.fetch.side_effect = error
            with self.assertRaises(SystemExit) as stopped:
                a.main('force')
            self.assertEqual(stopped.exception.code, 5)
            self.assertEqual(old, (self.tree(a.Q), self.tree(a.W)))
            self.assertNotIn('stop', [call.args[1] for call in a.rc.call_args_list])

    def test_force_second_backup_failure(self):
        self.fixture()
        a = self.a
        old = self.tree(a.W), self.tree(a.Q)
        with patch.object(a, 'snapshot', side_effect=[('snapshot', {}), OSError('full')]):
            with self.assertRaises(SystemExit) as stopped:
                a.main('force')
        self.assertEqual(stopped.exception.code, 8)
        self.assertNotIn('stop', [c.args[1] for c in a.rc.call_args_list])
        self.assertEqual(old, (self.tree(a.W), self.tree(a.Q)))

    def test_force_failed_start(self):
        self.fixture()
        a = self.a
        old = {p: p.read_bytes() for p in a.Q.iterdir()}
        a.ready.side_effect = [False, True]
        with self.assertRaises(SystemExit):
            a.main('force-quic')
        self.assertEqual(old, {p: p.read_bytes() for p in a.Q.iterdir()})
        self.assertEqual(a.ready.call_args.args, (a.SQ, 'hybrid'))
        self.assertFalse((a.B / a.SQ).exists())

    def test_force_busy(self):
        self.fixture()
        a = self.a
        with (a.D / 'lock').open('a') as lock:
            a.fcntl.flock(lock, a.fcntl.LOCK_EX)
            with self.assertRaises(SystemExit) as stopped:
                a.main('force')
        self.assertEqual(stopped.exception.code, 7)
        a.fetch.assert_not_called()
        a.rc.assert_not_called()

    def test_force_port_conflict(self):
        self.fixture()
        a = self.a
        a.rc.return_value = False
        a.out.side_effect = None
        a.out.return_value = 'busy'
        with patch.dict(os.environ, WARP_FORCE_PORT='1'), patch.object(a.os, 'kill') as kill:
            with self.assertRaises(SystemExit) as stopped:
                a.main('force-quic')
            self.assertEqual(stopped.exception.code, 4)
            kill.assert_not_called()
        a.fetch.assert_not_called()

    def test_force_no_disk(self):
        self.fixture()
        a = self.a
        with patch.object(a.shutil, 'disk_usage') as usage:
            usage.return_value.free = 0
            with self.assertRaises(SystemExit) as stopped:
                a.main('force')
        self.assertEqual(stopped.exception.code, 8)
        self.assertNotIn('stop', [c.args[1] for c in a.rc.call_args_list])

    def test_env_cannot_trigger_reset(self):
        self.fixture()
        a = self.a
        with patch.dict(os.environ, WARP_FORCE='1'):
            a.main('quic')
        self.assertEqual(a.mode(), 'hybrid')

    def test_entrypoints(self):
        a = self.a
        a.W.rmdir()
        with patch.object(a, "prepare", return_value=({}, False)), patch.object(a, "install") as install, patch.object(
            a, "manage"
        ) as manage, patch.object(a.os, "geteuid", return_value=0), patch.dict(os.environ):
            a.main("warp")
            self.assertEqual(install.call_args.args[0], a.WG)
            manage.assert_not_called()
            a.main("warpctl", "status")
            manage.assert_called_with(a.WG, ("status",))


class TestSingbox(unittest.TestCase):
    def setUp(self):
        import types
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.sb = sb = types.ModuleType('helper')
        exec(script.read_text().split("<<'SB_PY'\n")[1].split('\nSB_PY\n')[0], sb.__dict__)
        sb.ROOT = self.root
        self.config = self.root / 'config.json'
        self.params = self.root / 'params.env'
        self.config.write_text('{"route":{"final":"previous"}}')
        self.params.write_text('sample')
        for obj in [patch.object(sb, 'activate'), patch.object(sb, 'rc', return_value=True),
                    patch.object(sb.subprocess, 'run')]:
            obj.start()
            self.addCleanup(obj.stop)

    def test_pair_restore(self):
        self.sb.apply('backup')
        self.sb.apply('on')
        self.params.write_text('modified')
        self.sb.apply('restore')
        self.assertEqual(self.params.read_text(), 'sample')
        self.assertEqual(json.loads(self.config.read_text())['route']['final'], 'previous')
        self.assertFalse((self.root / '.warp-route.json').exists())

    def test_restore_rejects_invalid_backup(self):
        self.sb.apply('backup')
        next(self.root.glob('backups/manual-*/params.env')).write_text('bad')
        with self.assertRaises(ValueError):
            self.sb.apply('restore')
        self.sb.activate.assert_not_called()
        self.assertEqual(self.params.read_text(), 'sample')

    def test_restart_failure(self):
        self.sb.apply('backup')
        self.params.write_text('later')
        self.config.write_text('{}')
        self.sb.activate.side_effect = [RuntimeError(), None]
        with self.assertRaises(RuntimeError):
            self.sb.apply('restore')
        self.assertEqual(self.config.read_text(), '{}')
        self.assertEqual(self.params.read_text(), 'later')
        self.assertEqual(self.sb.activate.call_count, 2)

    def test_switch_roundtrip(self):
        for cfg in ({}, {'route': {'final': 'custom'}}, {'route': {'rules': []}}):
            self.config.write_text(json.dumps(cfg))
            for cmd in ('on', 'on', 'off', 'off'):
                self.sb.apply(cmd)
            self.assertEqual(json.loads(self.config.read_text()), cfg)

    def test_preserve_existing(self):
        self.config.write_text('{"outbounds":[{"tag":"warp"}]}')
        for cmd in ('on', 'off'):
            with self.assertRaises(ValueError):
                self.sb.apply(cmd)
        self.sb.activate.assert_not_called()


if __name__ == "__main__":
    unittest.main(verbosity=2)