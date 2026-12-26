#!/usr/bin/env python3
"""Advisory, visual-only Codex lifecycle hook for local macOS.

Never executes a tool payload. Never reads text/screenshots/coordinates from it.
No tool permissions, model input or results are modified.
"""
import hashlib
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

MATCH = re.compile(r"^(?:mcp__(?:cua_repl|unified_computer_use|computer_use)__[A-Za-z0-9_]+|computer_use)$")
APP = Path.home() / "Applications/猫猫光标.app/Contents/MacOS/CatCursor"

def main():
    try:
        data = json.load(sys.stdin)
        phase = {"PreToolUse":"start","PostToolUse":"end"}.get(data.get("hook_event_name"))
        name = data.get("tool_name", "")
        if not phase or not isinstance(name,str) or not MATCH.fullmatch(name) or not APP.is_file():
            return
        # Only use a disposable correlation hash. Do not retain any tool input,
        # prompt, screenshot, transcript or account information.
        token = hashlib.sha256((str(data.get("session_id",""))+"\0"+str(data.get("tool_use_id",""))).encode()).hexdigest()[:24]
        proc = subprocess.run([str(APP), "--ai-notice", phase, token],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=2)
        if proc.returncode == 0:
            state = Path.home()/"Library/Caches/CatCursor/last-hook.json"
            state.parent.mkdir(parents=True,exist_ok=True)
            tmp=state.with_name(f"last-hook-{os.getpid()}.tmp")
            tmp.write_text(json.dumps({"phase":phase,"tool":name,"time":time.time()}))
            os.replace(tmp,state)
    except Exception:
        return
if __name__=="__main__":
    main()
