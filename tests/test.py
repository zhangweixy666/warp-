import importlib.util, os, socket, subprocess, tempfile, time, unittest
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
        with self.assertRaises(SystemExit):
            a.guard(a.SQ, True)
        (a.Q / a.MARK).touch()
        (a.I / a.SQ).write_text("# foreign")
        with self.assertRaises(SystemExit):
            a.guard(a.SQ)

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

    def test_hash(self):
        a = self.a
        p = self.root / "download"
        p.write_bytes(b"bad")
        with patch.object(a, "run"):
            with self.assertRaises(SystemExit):
                a.fetch("unused", p, "0" * 64)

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
            a, "out", return_value="shadowquic 0.4.15"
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

    def test_invalid_migration(self):
        a = self.a
        (a.W / "reg.json").write_text("{}")
        (a.B / "warp").write_bytes(b"other")
        with patch.object(a, "run") as r:
            with self.assertRaises(SystemExit):
                a.migrate()
            r.assert_not_called()
        self.assertFalse((a.W / a.MARK).exists())

    def test_entrypoints(self):
        a = self.a
        a.W.rmdir()
        with patch.object(a, "install") as install, patch.object(
            a, "manage"
        ) as manage, patch.object(a.os, "geteuid", return_value=0), patch.dict(os.environ):
            a.main("warp")
            self.assertEqual(install.call_args.args[0], a.WG)
            manage.assert_not_called()
            a.main("warpctl", "status")
            manage.assert_called_with(a.WG, ("status",))


if __name__ == "__main__":
    unittest.main(verbosity=2)
