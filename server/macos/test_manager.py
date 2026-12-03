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
        with patch.object(m,"owned_plist",return_value=False),patch.object(m,"loaded",return_value=False),patch.object(m,"port_free",return_value=False),patch.object(m,"read_key",return_value=(Path("key"),"test")),patch.object(m,"local_api",return_value={"status":"ok","service":"ACE-Step API"}):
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

if __name__=="__main__":unittest.main()
