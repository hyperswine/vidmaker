#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.10,<3.13"
# dependencies = ["kokoro-onnx>=0.4", "soundfile", "numpy"]
# ///
"""Speak the screw cinematic's narration with Kokoro (open weights, Apache 2.0).

    ./narrate.py OUT_DIR [--script picture|sections] [--voice bm_george] [--speed 0.9]

Writes one WAV per line (line1.wav ...) so each can be checked and placed on
its own. The model files (kokoro-v1.0.onnx, voices-v1.0.bin, from the
kokoro-onnx releases) are read from ~/.cache/kokoro or $KOKORO_DIR.
"""
import argparse
import os

import soundfile as sf
from kokoro_onnx import Kokoro

# Scripts: (start in seconds, text). One WAV per entry, so every phrase is
# placed on its own.
SCRIPTS = {
  # Follows the score's sections: bass alone, strings at 7.5 s, build at 15 s, reveal at 20 s.
  "sections": [
    (1.0, "Behold. The greatest screw ever made."),
    (7.6, "M three, by eight. Three millimetres across. Eight millimetres long. With a thread pitch of half a millimetre."),
    (15.5, "A knurled head. A hex socket, two and a half millimetres wide."),
    (21.2, "Stainless steel. Machined to perfection."),
    (26.0, "Behold... the screw."),
  ],
  # Follows the picture: each phrase is said while its subject fills the frame
  # (threads 2-10 s, knurled head 12-15 s, hex socket 16-21 s, whole screw from 22 s),
  # and nothing is spoken across the impact at 20 s.
  "picture": [
    (1.0, "Behold."),
    (3.2, "A thread pitch of half a millimetre."),
    (7.8, "M three, by eight. Three millimetres across. Eight millimetres long."),
    (13.2, "A knurled head."),
    (16.3, "A hex socket, two and a half millimetres wide."),
    (22.3, "Stainless steel. Machined to perfection."),
    (26.3, "The greatest screw ever made."),
  ],
}


def main():
  p = argparse.ArgumentParser()
  p.add_argument("out")
  p.add_argument("--voice", default="bm_george")
  p.add_argument("--speed", type=float, default=0.9)
  p.add_argument("--script", choices=sorted(SCRIPTS), default="picture")
  args = p.parse_args()
  models = os.environ.get("KOKORO_DIR", os.path.expanduser("~/.cache/kokoro"))
  kokoro = Kokoro(os.path.join(models, "kokoro-v1.0.onnx"), os.path.join(models, "voices-v1.0.bin"))
  os.makedirs(args.out, exist_ok=True)
  for i, (start, text) in enumerate(SCRIPTS[args.script], 1):
    samples, rate = kokoro.create(text, voice=args.voice, speed=args.speed, lang="en-gb" if args.voice[0] == "b" else "en-us")
    path = os.path.join(args.out, f"line{i}.wav")
    sf.write(path, samples, rate)
    print(f"{path}\t{start}\t{len(samples) / rate:.2f}\t{text}")


if __name__ == "__main__":
  main()
