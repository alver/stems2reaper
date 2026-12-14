# Self-check for analyze.py's stem lookup:  python tests/test_analyze.py
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import analyze as an  # noqa: E402

with tempfile.TemporaryDirectory() as tmp:
    d = Path(tmp)
    for n in ["instrum.mp3", "instrum_v2.mp3", "instrum_v4.mp3", "instrum_v4.wav",
              "drums/drums-kick.mp3", "drums/drums-kick_v3.flac", "drums/drums-kick-x_v4.mp3",
              "vocals/vocals-lead-v1_v4.mp3"]:
        (d / n).parent.mkdir(exist_ok=True)
        (d / n).write_text("")

    def rel(r):
        p = an.find_stem(d, r)
        return p and p.relative_to(d).as_posix()

    assert rel("instrum") == "instrum_v4.wav"                  # newest version, lossless first
    assert rel("drums/drums-kick") == "drums/drums-kick_v3.flac"  # drums-kick-x is another stem
    assert rel("vocals/vocals-lead-v1") == "vocals/vocals-lead-v1_v4.mp3"  # "-v1" is not a version
    assert rel("vocals/vocals-lead") is None and rel("nope/x") is None

assert int(an.FOLDER_BPM.search("52 - The Kids Aren_t Alright (188 BPM)")[1]) == 188
assert an.FOLDER_BPM.search("42 Rollin") is None
print("OK")
