"""Remocn Studio 送信コマンドのテスト。画面操作は行わない。"""
import importlib.util
import io
import json
import subprocess
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    "remocn_send", Path(__file__).parents[1] / "scripts" / "remocn_send.py"
)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

class TestRemocnSend(unittest.TestCase):
    def run_main(self, argv, response, body=""):
        stdout, stderr = io.StringIO(), io.StringIO()
        stdin = io.TextIOWrapper(io.BytesIO(body.encode("utf-8")), encoding="utf-8")
        with tempfile.TemporaryDirectory() as directory, \
                patch.object(module.tempfile, "gettempdir", return_value=directory), \
                patch.object(module.subprocess, "run", return_value=response) as run, \
                patch.object(module.sys, "platform", "darwin"), patch.object(module.sys, "stdin", stdin), \
                redirect_stdout(stdout), redirect_stderr(stderr):
            code = module.main(argv)
        return code, stdout.getvalue(), stderr.getvalue(), run

    def test_dry_run_passes_japanese_and_newlines_via_stdin(self):
        body = "日本語の依頼\n\n次の行🎬\n"
        response = subprocess.CompletedProcess([], 0, '{"target":"テスト","status":"dry-run"}', "")
        code, stdout, _, run = self.run_main(["--chat", "テスト", "--dry-run"], response, body)
        request = json.loads(run.call_args.kwargs["input"])
        self.assertEqual(request, {"mode": "chat", "match": "テスト", "body": body, "dryRun": True})
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(stdout)["status"], "dry-run")

    def test_distinguishes_unconfirmed_send(self):
        response = subprocess.CompletedProcess([], 0, '{"status":"sent","arrival":"unknown"}', "")
        code, stdout, _, _ = self.run_main(["--current", "本文"], response)
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(stdout)["message"], "送信操作のみ・到達未確認")

    def test_surfaces_accessibility_error(self):
        response = subprocess.CompletedProcess([], 1, "", "アクセシビリティの許可がありません。")
        code, stdout, stderr, _ = self.run_main(["--new", "動画", "本文"], response)
        self.assertEqual(code, 1)
        self.assertEqual(stdout, "")
        self.assertIn("アクセシビリティ", stderr)
