import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from macos import manager_backend as m

class ManagerTests(unittest.TestCase):
    def test_stage_is_stable_and_contains_no_secrets(self):
        with tempfile.TemporaryDirectory() as d, patch.object(m,"SUPPORT",Path(d)):
            first=m.stage()
            self.assertEqual(first,m.stage())
            self.assertEqual(set(p.name for p in first.iterdir()),set(m.FILES))
    def test_existing_port_never_killed(self):
        with patch.object(m,"loaded",return_value=False),patch.object(m,"port_free",return_value=False),patch.object(m,"runctl") as ctl:
            with self.assertRaisesRegex(RuntimeError,"已有服务"):m.start({})
            ctl.assert_not_called()
    def test_unowned_agent_never_stopped(self):
        with patch.object(m,"owned_plist",return_value=False),patch.object(m,"runctl") as ctl:
            with self.assertRaisesRegex(RuntimeError,"未找到"):m.stop({})
            ctl.assert_not_called()
    def test_config_busy_blocks_changes(self):
        with patch.object(m,"models",return_value={"busy":True}),patch.object(m,"local_api") as api:
            with self.assertRaisesRegex(RuntimeError,"任务运行中"):m.save_models({})
            api.assert_not_called()
    def test_foreign_status_not_marked_ready(self):
        with patch.object(m,"owned_plist",return_value=False),patch.object(m,"loaded",return_value=False),patch.object(m,"port_free",return_value=False),patch.object(m,"read_key",return_value=(Path("key"),"test")),patch.object(m,"caddy_reachable",return_value=False),patch.object(m,"caddy_status",return_value={}),patch.object(m,"local_api",return_value={"status":"ok","service":"ACE-Step API"}):
            result=m.status({"key":"key"})
            self.assertFalse(result["health"])
            self.assertFalse(result["managed"])
    def test_tls_probe_checks_bad_key_and_admin(self):
        from unittest.mock import MagicMock
        with patch.object(m,"read_key",return_value=(Path("key"),"test")),patch.object(m.ssl,"SSLContext"),patch.object(m,"admin_key",return_value="admin-test"),patch.object(m,"LocalTLS") as tls:
            c=tls.return_value
            answers=[(200,b'{"data":{"gateway":true,"status":"ok"}}'),(401,b""),(401,b""),(403,b"")]
            responses=[]
            for code,body in answers:
                response=MagicMock(status=code);response.read.return_value=body;responses.append(response)
            c.getresponse.side_effect=responses
            self.assertIn("验证通过",m.tls_check({"key":"key","cert":"root.crt","root":"."})["message"])

    def test_logs_redact_keys_and_bound_output(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);data=root/"muse_data";data.mkdir()
            key=root/"key";key.write_text("a"*64);key.chmod(0o600)
            admin=data/"admin_key.txt";admin.write_text("b"*64);admin.chmod(0o600)
            (data/"engine.log").write_text(("older line\n"*10000)+"Authorization: Bearer "+"a"*64+"\n"+"b"*64+"\nfinished\n")
            value=m.read_logs({"root":d,"key":str(key),"logKind":"engine"})["logText"]
            self.assertNotIn("a"*64,value)
            self.assertNotIn("b"*64,value)
            self.assertIn("[REDACTED]",value)
            self.assertTrue(value.endswith("finished"))
            self.assertLessEqual(len(value.splitlines()),400)
    def test_tls_lan_host_rejects_public_addresses(self):
        with self.assertRaises(ValueError):m.local_host({"local":"8.8.8.8"})
        self.assertEqual(m.local_host({"local":"192.168.1.108"}),"192.168.1.108")
    def test_no_redirect_with_credentials(self):
        handler=m.NoRedirect()
        self.assertIsNone(handler.redirect_request(None,None,302,"",{}, "http://example.com"))

    def test_admin_override_uses_selected_file(self):
        with patch.object(m,"admin_key",return_value="test") as read:
            self.assertEqual(m.configured_admin({"root":".","adminKeyFile":"/tmp/actual-admin"}),"test")
            read.assert_called_once_with(m.resolve("."),"/tmp/actual-admin")

    def test_detect_is_read_only_and_preserves_unambiguous_paths(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)/"ace";(root/"acestep").mkdir(parents=True)
            (root/"acestep"/"api_server.py").touch()
            (root/"checkpoints"/"acestep-v15-turbo").mkdir(parents=True)
            (root/"muse_data").mkdir()
            admin=root/"muse_data"/"admin_key.txt";admin.write_text("a"*64);admin.chmod(0o600)
            key=root/"key";key.write_text("b"*64);key.chmod(0o600)
            with patch.object(m,"HOME",Path(d)),patch.object(m,"port_free",return_value=False),patch.object(m,"local_api",return_value={"gateway":True}),patch.object(m,"runctl") as ctl:
                reply=m.detect({"root":str(root),"python":sys.executable,"key":str(key)})
                self.assertEqual(reply["detected"]["adminKeyFile"],str(admin.resolve()))
                self.assertNotIn("a"*64,json.dumps(reply))
                ctl.assert_not_called()

    def test_caddy_matches_only_listener_ancestor(self):
        with patch.object(m,"caddy_listener_pids",return_value={100}),patch.object(m,"process_ancestors",return_value={100,50}),patch.object(m,"caddy_agent_labels",return_value=["local.caddy","other.caddy"]),patch.object(m,"caddy_agent_pid",side_effect=[50,99]):
            info=m.caddy_status({})
            self.assertEqual(info["caddyLabel"],"local.caddy")
            self.assertTrue(info["caddyRestartable"])
    def test_caddy_ambiguous_service_refuses_restart(self):
        with patch.object(m,"caddy_listener_pids",return_value={100}),patch.object(m,"process_ancestors",return_value={100,50}),patch.object(m,"caddy_agent_labels",return_value=["a.caddy","b.caddy"]),patch.object(m,"caddy_agent_pid",side_effect=[50,100]):
            info=m.caddy_status({})
            self.assertFalse(info["caddyRestartable"])
        with patch.object(m,"caddy_status",return_value=info),patch.object(m,"runctl") as ctl:
            with self.assertRaisesRegex(RuntimeError,"拒绝重启"):m.restart_caddy({})
            ctl.assert_not_called()
    def test_caddy_restart_blocks_busy_gateway(self):
        info={"caddyRestartable":True,"caddyLabel":"local.caddy","caddyPid":100}
        with patch.object(m,"caddy_status",return_value=info),patch.object(m,"port_free",return_value=False),patch.object(m,"configured_admin",return_value="test"),patch.object(m,"local_api",return_value={"active":True}),patch.object(m,"runctl") as ctl:
            with self.assertRaisesRegex(RuntimeError,"任务进行中"):m.restart_caddy({})
            ctl.assert_not_called()
    def test_caddy_restart_preserves_agent_and_confirms_new_pid(self):
        from unittest.mock import MagicMock
        old={"caddyRestartable":True,"caddyLabel":"local.caddy","caddyPid":100}
        new={**old,"caddyPid":101}
        with patch.object(m,"caddy_status",side_effect=[old,old,new]),patch.object(m,"port_free",return_value=True),patch.object(m,"runctl",return_value=MagicMock(returncode=0)) as ctl,patch.object(m,"caddy_reachable",return_value=True),patch.object(m,"tls_check",return_value={"message":"鉴权验证通过"}):
            result=m.restart_caddy({"cert":"root.crt"})
            self.assertTrue(result["caddyTLSVerified"])
            ctl.assert_called_once_with("kickstart","-k",m.DOMAIN+"/local.caddy")

    def test_logs_use_workbuddy_root_and_real_agent_destinations(self):
        import plistlib
        with tempfile.TemporaryDirectory() as d, patch.object(m,"HOME",Path(d)),patch.object(m,"SUPPORT",Path(d)/"support"):
            home=Path(d)
            deployed=home/".local/share/muse-ace-root/muse_data";deployed.mkdir(parents=True)
            (deployed/"engine.log").write_text("actual engine output")
            stale=home/"Desktop/ACE-Step-1.5/muse_data";stale.mkdir(parents=True)
            (stale/"engine.log").write_text("old output")
            agents=home/"Library/LaunchAgents";agents.mkdir(parents=True)
            cfg=home/".config/muse";cfg.mkdir(parents=True)
            out=cfg/"gateway.stdout.log";out.write_text("live gateway")
            err=cfg/"gateway.stderr.log";err.write_text("gateway error")
            caddy=cfg/"caddy.log";caddy.write_text("caddy output")
            for label,stdout,stderr in (("com.muse.gateway",out,err),("com.caddy.server",caddy,caddy)):
                (agents/(label+".plist")).write_bytes(plistlib.dumps({"Label":label,"StandardOutPath":str(stdout),"StandardErrorPath":str(stderr)}))
            c={"root":str(stale.parent)}
            for kind,expected in (("engine","actual engine output"),("gateway","live gateway"),("error","gateway error"),("caddy","caddy output")):
                result=m.read_logs({**c,"logKind":kind})
                self.assertTrue(result["logAvailable"])
                self.assertEqual(result["logText"],expected)

    def test_logs_refuse_non_log_secret_and_missing_paths(self):
        import plistlib
        with tempfile.TemporaryDirectory() as d,patch.object(m,"HOME",Path(d)):
            root=Path(d);agents=root/"Library/LaunchAgents";agents.mkdir(parents=True)
            secret=root/"admin_key.txt";secret.write_text("never display")
            (agents/"com.caddy.server.plist").write_bytes(plistlib.dumps({"Label":"com.caddy.server","StandardOutPath":str(secret)}))
            result=m.read_logs({"root":d,"logKind":"caddy"})
            self.assertFalse(result["logAvailable"])
            self.assertNotIn("never display",result["logText"])

if __name__=="__main__":unittest.main()
