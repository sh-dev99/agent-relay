#!/usr/bin/env python3
"""macOSの画面からRemocn Studioのチャットへ文章を送る。"""
from __future__ import annotations

import fcntl
import json
import os
import subprocess
import sys
import tempfile
from argparse import ArgumentParser
from pathlib import Path

HELPER = Path(__file__).resolve().with_name("remocn_ax.swift")

def main(argv: list[str] | None = None) -> int:
    parser = ArgumentParser(description="Remocn Studioのチャットへ文章を送る")
    target = parser.add_mutually_exclusive_group(required=True)
    target.add_argument("--chat", help="既存チャット名の一部")
    target.add_argument("--new", help="新しいチャットを開く動画名の一部")
    target.add_argument("--current", action="store_true", help="開いているチャット")
    parser.add_argument("text", nargs="?", help="本文（省略時はUTF-8の標準入力）")
    parser.add_argument("--sender", help="本文の先頭に付ける送り主名")
    parser.add_argument("--message-id", help="本文に付ける照合用ID")
    parser.add_argument("--dry-run", action="store_true", help="画面を書き換えずに宛先を確認")
    args = parser.parse_args(argv)

    mode = "current" if args.current else "chat" if args.chat is not None else "new"
    match = (args.chat if mode == "chat" else args.new) or ""
    if mode != "current" and not match.strip():
        parser.error("チャット名または動画名を指定してください")
    try:
        body = args.text if args.text is not None else sys.stdin.buffer.read().decode("utf-8")
    except (OSError, UnicodeDecodeError) as exc:
        parser.error(f"標準入力からUTF-8の本文を読み込めません: {exc}")
    if not body.strip():
        parser.error("本文が空です")
    header = []
    if args.sender:
        header.append(f"{args.sender}から")
    if args.message_id:
        header.append(f"メッセージ ID: {args.message_id}")
    if header:
        body = "\n".join(header) + "\n\n" + body

    if sys.platform != "darwin":
        print("Remocn Studioへの送信はmacOSで実行してください。", file=sys.stderr)
        return 1
    request = {"mode": mode, "match": match.strip(), "body": body, "dryRun": args.dry_run}
    work_dir = Path(tempfile.gettempdir()) / f"agent-relay-remocn-{os.getuid()}"
    try:
        work_dir.mkdir(mode=0o700, exist_ok=True)
        with (work_dir / "gui.lock").open("a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                print("別のリモスタ送信コマンドが実行中です。完了後に実行してください。", file=sys.stderr)
                return 1
            result = subprocess.run(
                ["/usr/bin/swift", "-module-cache-path", str(work_dir / "swift-cache"), str(HELPER)],
                input=json.dumps(request), capture_output=True, encoding="utf-8", check=False,
            )
    except OSError as exc:
        print(f"画面操作を起動できません。Xcode Command Line Toolsを確認してください: {exc}",
              file=sys.stderr)
        return 1

    diagnostic = result.stderr.strip()
    if result.returncode:
        print(diagnostic or "画面操作の結果が不明です。会話を確認してください。", file=sys.stderr)
        # 直接送信コマンドの宛先エラーは従来どおり3を返す。
        return 3 if result.returncode in (3, 5) else 1
    if diagnostic:
        print(diagnostic, file=sys.stderr)
    try:
        output = json.loads(result.stdout)
        expected_status = "dry-run" if args.dry_run else "sent"
        if not isinstance(output, dict) or output.get("status") != expected_status:
            raise ValueError("画面操作の結果が依頼と一致しません")
    except ValueError:
        print("画面操作の結果を読み取れません。会話を確認してください。", file=sys.stderr)
        return 1

    if output["status"] == "dry-run":
        output["message"] = "宛先を確認しました（dry-run）"
    elif output.get("arrival") == "confirmed":
        output["message"] = "到達確認済み"
    else:
        output["message"] = "送信操作のみ・到達未確認"
    if args.message_id:
        output["message_id"] = args.message_id
    print(json.dumps(output, ensure_ascii=False))
    return 0

if __name__ == "__main__":
    sys.exit(main())
