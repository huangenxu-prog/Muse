import ssl
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock,patch
from server import muse_caddy as c

class CaddyLifecycle(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root=Path(self.tmp.name)/"ACE-Step-1.5"
        root.mkdir()
        data=root/"muse_data";data.mkdir()
        self.ctrl=c.CaddyController(root,data)
        self.ctrl.config.write_text("tls internal\nheader Authorization Bearer {$ACESTEP_API_KEY}",encoding="utf-8")
        self.ctrl.ca.parent.mkdir(parents=True)
        self.ctrl.ca.write_text("fixture")
        self.ctrl.ca.with_name("root.key").write_text("fixture")
        self.ctrl.reset("test-secret")

    @patch.object(c,"port_busy",return_value=False)
    @patch.object(c,"find_caddy",return_value="caddy.exe")
    @patch.object(c.subprocess,"Popen")
    def test_start_owned_stop_and_existing_config(self,popen,find,busy):
        proc=Mock();proc.poll.return_value=None;popen.return_value=proc
        original=self.ctrl.config.read_bytes()
        self.assertIn("启动",self.ctrl.ensure())
        self.ctrl.ensure()
        self.assertEqual(popen.call_count,1)
        self.assertEqual(popen.call_args.args[0][1:3],["run","--config"])
        self.assertEqual(popen.call_args.kwargs["env"]["ACESTEP_API_KEY"],"test-secret")
        self.assertEqual(self.ctrl.config.read_bytes(),original)
        self.assertTrue(self.ctrl.stop())
        proc.terminate.assert_called_once()
        self.assertFalse(self.ctrl.running())

    @patch.object(c,"port_busy",return_value=True)
    @patch.object(c.subprocess,"Popen")
    def test_never_stop_external(self,popen,busy):
        self.assertIn("已被占用",self.ctrl.ensure())
        self.assertTrue(self.ctrl.stop())
        popen.assert_not_called()

    @patch.object(c.subprocess,"Popen")
    def test_no_key_or_missing_ca_fails_closed(self,popen):
        self.ctrl.reset("")
        self.assertIn("缺少 API Key",self.ctrl.ensure())
        self.ctrl.reset("key")
        self.ctrl.ca.unlink()
        self.assertIn("禁止自动重建",self.ctrl.ensure())
        popen.assert_not_called()

    @patch.object(c,"https_health",return_value=True)
    @patch.object(c,"port_busy",return_value=False)
    @patch.object(c,"find_caddy",return_value="caddy.exe")
    @patch.object(c.subprocess,"Popen")
    def test_status_and_crash_no_unrequested_recovery(self,popen,find,busy,probe):
        p=Mock();p.poll.return_value=None;popen.return_value=p
        self.ctrl.ensure();self.ctrl.next_probe=0
        self.assertIn("验证通过",self.ctrl.ensure())
        probe.assert_called_with(self.ctrl.ca,"test-secret")
        p.poll.return_value=1
        self.assertIn("已退出",self.ctrl.ensure())
        self.ctrl.ensure()
        self.assertEqual(popen.call_count,1)

    @patch.object(c,"https_health",side_effect=ssl.SSLError("bad identity"))
    def test_tls_failure_not_reported_ready(self,probe):
        self.ctrl.proc=Mock();self.ctrl.proc.poll.return_value=None
        self.assertIn("尚未就绪",self.ctrl.ensure())

if __name__=="__main__":unittest.main()
