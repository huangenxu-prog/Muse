import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import httpx
from fastapi.testclient import TestClient

tmp=tempfile.TemporaryDirectory()
os.environ["MUSE_WEB_DB"]=str(Path(tmp.name)/"test.db")
os.environ["MUSE_WEB_INVITE"]="test-invite"
os.environ["ACESTEP_API_KEY"]="test-key"
os.environ["MUSE_WEB_HOST"]="testserver"
os.environ["MUSE_WEB_PORT"]="8003"
from web_preview import server

BASE="http://testserver:8003"
def reply(data):return httpx.Response(200,json={"code":200,"data":data})
class PreviewTest(unittest.TestCase):
    def setUp(self):
        self.a=TestClient(server.app,base_url=BASE,headers={"Origin":BASE})
        self.b=TestClient(server.app,base_url=BASE,headers={"Origin":BASE})
    def login(self,c):
        self.assertEqual(c.post("/api/invite",json={"invite":"test-invite"}).status_code,200)
    def test_invite_and_csrf(self):
        self.assertEqual(self.a.get("/api/health").status_code,401)
        self.assertEqual(self.a.post("/api/invite",json={"invite":"bad"}).status_code,403)
        self.assertEqual(self.a.post("/api/invite",json={"invite":"test-invite"},headers={"Origin":"http://bad"}).status_code,403)
        self.login(self.a)
        self.assertEqual(self.a.get("/v1/muse/config").status_code,404)
    def test_ownership_and_asset_isolation(self):
        self.login(self.a);self.login(self.b)
        ident="a"*48
        payload={"id":ident,"kind":"music","payload":{"prompt":"piano","lyrics":"[Instrumental]","audio_duration":30}}
        with patch.object(server,"upstream",return_value=reply({"task_id":ident})) as u:
            self.assertEqual(self.a.post("/api/submit",json=payload).status_code,200)
            self.assertEqual(u.call_args.args[1]["client_request_id"],ident)
            self.assertEqual(self.b.post("/api/submit",json=payload).status_code,409)
        self.assertEqual(self.b.post("/api/query",json={"id":ident}).status_code,404)
        self.assertEqual(self.b.post("/api/cancel",json={"id":ident}).status_code,404)
        with patch.object(server,"upstream",return_value=reply([{"status":1,"state":"succeeded","result":[{"file":"/v1/audio?path=work.wav","metas":{"duration":30}}]}])):
            self.assertEqual(self.a.post("/api/query",json={"id":ident}).json()["files"][0]["name"],"work.wav")
        self.assertEqual(self.b.get("/api/audio?name=work.wav").status_code,404)
        with patch.object(server,"upstream",return_value=httpx.Response(200,content=b"RIFF")):
            self.assertEqual(self.a.get("/api/audio?name=work.wav").content,b"RIFF")
    def test_audio_path_validation(self):
        self.assertIsNone(server.result_name("https://elsewhere/v1/audio?path=x.wav"))
        self.assertIsNone(server.result_name("/v1/audio?path=../x.wav"))
        self.assertEqual(server.result_name("/v1/audio?path=x.wav"),"x.wav")
if __name__=="__main__":unittest.main()
