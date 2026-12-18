#!/bin/bash
# Renders utterances.json to audio/<id>.wav (16 kHz mono 16-bit PCM) with macOS `say`
# and writes audio/manifest.json (refs + durations). audio/ is gitignored.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p audio
/usr/bin/python3 - <<'PY'
import json, subprocess, wave, os
u = json.load(open("utterances.json"))
out = []
for it in u["utterances"]:
    v = u["voices"][it["voice"]]
    path = f"audio/{it['id']}.wav"
    subprocess.run(["say", "-v", v["say_voice"], "-o", path, "--data-format=LEI16@16000", it["ref"]], check=True)
    with wave.open(path) as w:
        assert w.getframerate() == 16000 and w.getnchannels() == 1 and w.getsampwidth() == 2, path
        dur = w.getnframes() / w.getframerate()
    out.append({**it, "say_voice": v["say_voice"], "locale": v["locale"], "file": os.path.basename(path), "duration_s": round(dur, 4)})
json.dump({"source": "macOS say (synthetic stand-in for the owner's voice)", "format": "WAV 16 kHz mono PCM16", "utterances": out}, open("audio/manifest.json", "w"), indent=1)
print(f"wrote {len(out)} files, total {sum(o['duration_s'] for o in out):.1f} s")
PY
