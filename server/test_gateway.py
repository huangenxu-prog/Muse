"""Gateway contract tests: fake compute, real queue and cancellation state."""
import os
import tempfile
import time
import threading
import subprocess
import sys
import unittest
from unittest.mock import patch
from pathlib import Path

TMP=tempfile.TemporaryDirectory()
os.environ["MUSE_ACE_ROOT"]=TMP.name
os.environ.pop("ACESTEP_API_KEY",None)
from server import muse_gateway as g
from fastapi.testclient import TestClient

class QueueTest(unittest.TestCase):
    def test_terminate_real_child_process(self):
        child=subprocess.Popen([sys.executable,'-c','import time; time.sleep(60)'])
        g.child=child
        try:
            self.assertIsNone(child.poll())
            g.terminate()
            self.assertIsNotNone(child.poll())
            self.assertIsNone(g.child)
        finally:
            if child.poll() is None:
                child.kill();child.wait(timeout=5)
            g.child=None

    def test_music_does_not_require_lyrics_model(self):
        with patch.object(g,"ensure_engine",return_value={"models_initialized":True,"llm_initialized":False}),patch.object(g,"terminate"),patch.object(g,"call_music",return_value=[{"file":"mock.wav"}]):
            with TestClient(g.app) as c:
                ident=c.post("/release_task",json={"prompt":"manual lyric"}).json()["data"]["task_id"]
                deadline=time.monotonic()+5
                while time.monotonic()<deadline:
                    row=c.post("/query_result",json={"task_id_list":[ident]}).json()["data"][0]
                    if row["state"] in ("failed","succeeded"):break
                    time.sleep(.02)
                self.assertEqual(row["state"],"succeeded")
    def test_worker_launch_selects_only_required_model(self):
        class FakeChild:
            def poll(self):return None
        for kind in ("music","lyrics"):
            g.child=None
            j={"kind":kind,"config":dict(g.DEFAULT),"state":"running"}
            response={"models_initialized":kind=="music","llm_initialized":kind=="lyrics"}
            try:
                with patch.object(g,"stop",False),patch.object(g.subprocess,"Popen",return_value=FakeChild()) as popen,patch.object(g,"rpc",return_value=response):
                    self.assertEqual(g.ensure_engine(j),response)
                    cmd=popen.call_args.args[0]
                    self.assertTrue(cmd[1].endswith("lyrics_worker.py" if kind=="lyrics" else "start_muse.py"))
                    self.assertEqual(popen.call_args.kwargs["env"]["ACESTEP_INIT_LLM"],"false")
            finally:g.child=None;g.engine_health={}
    def test_gguf_lyrics_only_completion(self):
        j={"kind":"lyrics","config":{**g.DEFAULT,"lyrics_model":"gguf:test.gguf"},"state":"running","payload":{"prompt":"开心","duration":30}}
        with patch.object(g,"stop",False),patch.object(g,"rpc",return_value={"choices":[{"message":{"content":"[Verse]\\n今天很开心"}}]}) as rpc:
            self.assertIn("今天很开心",g.call_lyrics(j)[0]["lyrics"])
            self.assertEqual(rpc.call_args.args[0],"/v1/chat/completions")
            self.assertLessEqual(rpc.call_args.args[1]["max_tokens"],120)
    def test_gateway_capability(self):
        self.assertTrue(g.health()['data']['idempotent_submit'])

    def test_cancel_isolated_and_terminal(self):
        started=threading.Event()
        cleaned=threading.Event()
        def music(j):
            started.set()
            while True:
                g.check_cancel(j)
                time.sleep(.01)
        def terminate():
            cleaned.set()
        def query(c,id):
            return c.post("/query_result",json={"task_id_list":[id]}).json()["data"][0]
        def wait(c,id,state):
            deadline=time.monotonic()+5
            while time.monotonic()<deadline:
                row=query(c,id)
                if row["state"]==state:return row
                time.sleep(.02)
            self.fail("job did not reach "+state+": "+str(query(c,id)))
        with patch.object(g,"ensure_engine",return_value={"models_initialized":True,"llm_initialized":True}), patch.object(g,"call_music",side_effect=music), patch.object(g,"call_lyrics",return_value=[{"lyrics":"test lyrics"}]), patch.object(g,"terminate",side_effect=terminate):
            with TestClient(g.app) as c:
                self.assertEqual(c.get("/v1/muse/config").status_code,401)
                rid="a"*48
                req={"prompt":"music","client_request_id":rid}
                a=c.post("/release_task",json=req).json()["data"]["task_id"]
                self.assertTrue(started.wait(3))
                self.assertEqual(c.post("/release_task",json=req).json()["data"]["task_id"],a)
                self.assertEqual(c.post("/release_task",json={**req,"prompt":"different"}).status_code,409)
                self.assertEqual(c.post("/release_task",json={"prompt":"second song"}).status_code,409)
                self.assertEqual(c.post("/v1/muse/lyrics_task",json={"prompt":"lyrics"}).status_code,409)
                self.assertEqual(len(g.queue),0)
                self.assertEqual(query(c,a)["state"],"running")
                self.assertEqual(c.post("/v1/muse/cancel",json={"task_id":a}).json()["data"]["state"],"cancelling")
                wait(c,a,"cancelled")
                self.assertTrue(cleaned.is_set())
                b=c.post("/v1/muse/lyrics_task",json={"prompt":"lyrics"}).json()["data"]["task_id"]
                wait(c,b,"succeeded")
                self.assertEqual(query(c,a)["status"],3)
                self.assertEqual(c.get("/v1/audio",params={"path":"../config.json"}).status_code,404)
                self.assertTrue(Path(g.STATE).exists())

    def test_model_load_failure_rolls_back(self):
        old=dict(g.DEFAULT)
        new={**old,"music_model":"acestep-v15-test"}
        g.config.clear();g.config.update(new)
        g.last_good=old
        try:
            with patch.object(g,"ensure_engine",side_effect=RuntimeError("mock load failure")),patch.object(g,"terminate"):
                with TestClient(g.app) as c:
                    ident=c.post("/release_task",json={"prompt":"test"}).json()["data"]["task_id"]
                    deadline=time.monotonic()+5
                    while time.monotonic()<deadline:
                        row=c.post("/query_result",json={"task_id_list":[ident]}).json()["data"][0]
                        if row["state"]=="failed":break
                        time.sleep(.02)
                    self.assertEqual(row["state"],"failed")
                    self.assertEqual(g.config,old)
                    self.assertIn("恢复",g.config_notice)
        finally:
            g.config.clear();g.config.update(old)

class MusicQualityTest(unittest.TestCase):
    def test_explicit_voice_overrides_conflicting_caption(self):
        for voice,expected in (("male","male solo singing"),("female","female solo singing"),("duet","male and female duet")):
            with self.subTest(voice=voice),patch.object(g,"submit",return_value={}) as submit:
                lyric="[Verse 1]\n原有歌词\n[Chorus]\n保持原样"
                g.release({"prompt":"piano, female vocals, male vocals, harmonies","voice":voice,"lyrics":lyric,"audio_duration":60},authorization="")
                kind,payload,_=submit.call_args.args
                self.assertEqual(kind,"music")
                self.assertEqual(payload["lyrics"],lyric)
                self.assertNotIn("voice",payload)
                self.assertIn(expected,payload["prompt"])
                self.assertNotIn("no female",payload["prompt"])
                self.assertNotIn("no male",payload["prompt"])
                self.assertIn("around 4 seconds",payload["prompt"])
                if voice=="male":self.assertNotIn("female",payload["prompt"])
                if voice=="female":self.assertNotRegex(payload["prompt"],r"\\bmale\\b")
    def test_legacy_last_explicit_voice_and_auto(self):
        self.assertIn("male solo singing",g.normalize_vocal("piano, female vocals, male vocals, Mandarin Chinese vocals"))
        self.assertEqual(g.normalize_vocal("piano, female vocals","auto"),"piano, female vocals")
    def test_intro_targets_and_instrumental(self):
        for duration,target in ((15,"immediate lead vocal"),(30,"around 2 seconds"),(60,"around 4 seconds"),(120,"around 6 seconds"),(180,"around 8 seconds"),(300,"around 10 seconds")):
            with self.subTest(duration=duration):
                caption=g.arrange_intro("piano, long intro, warm strings",duration)
                self.assertIn(target,caption)
                self.assertNotIn("long intro",caption)
                self.assertIn("warm strings",caption)
        with patch.object(g,"submit",return_value={}) as submit:
            g.release({"prompt":"piano, male vocals","voice":"male","lyrics":"[Instrumental]","audio_duration":30},authorization="")
            payload=submit.call_args.args[1]
            self.assertEqual(payload["lyrics"],"[Instrumental]")
            self.assertNotIn("male",payload["prompt"])
            self.assertNotIn("lead singing",payload["prompt"])

if __name__=="__main__":unittest.main()
