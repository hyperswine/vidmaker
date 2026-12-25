#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.10,<3.13"
# dependencies = ["kokoro-onnx>=0.4", "soundfile", "numpy"]
# ///
"""Speak a narration script with Kokoro (open weights, Apache 2.0).

    tools/narrate.py SCRIPT.txt OUT_DIR [--voice bm_george] [--speed 0.9]

SCRIPT.txt has one phrase per line, `START_SECONDS | text`; blank lines and
lines starting with # are skipped. Each phrase becomes its own WAV
(line1.wav ...), so every one can be checked and placed separately, and a
table of `path, start, length, text` is printed. The model files
(kokoro-v1.0.onnx, voices-v1.0.bin, from the kokoro-onnx releases) are read
from ~/.cache/kokoro or $KOKORO_DIR.
"""
import argparse
import os
import sys

import soundfile as sf
from kokoro_onnx import Kokoro


def read_script(path):
  lines = []
  for n, raw in enumerate(open(path, encoding="utf-8"), 1):
    raw = raw.strip()
    if not raw or raw.startswith("#"):
      continue
    start, sep, text = raw.partition("|")
    try:
      lines.append((float(start), text.strip()))
    except ValueError:
      sep = ""
    if not sep or not text.strip():
      sys.exit(f"{path}:{n}: expected 'START_SECONDS | text'")
  return lines


def main():
  p = argparse.ArgumentParser()
  p.add_argument("script")
  p.add_argument("out")
  p.add_argument("--voice", default="bm_george")
  p.add_argument("--speed", type=float, default=0.9)
  args = p.parse_args()
  models = os.environ.get("KOKORO_DIR", os.path.expanduser("~/.cache/kokoro"))
  kokoro = Kokoro(os.path.join(models, "kokoro-v1.0.onnx"), os.path.join(models, "voices-v1.0.bin"))
  os.makedirs(args.out, exist_ok=True)
  for i, (start, text) in enumerate(read_script(args.script), 1):
    samples, rate = kokoro.create(text, voice=args.voice, speed=args.speed, lang="en-gb" if args.voice[0] == "b" else "en-us")
    path = os.path.join(args.out, f"line{i}.wav")
    sf.write(path, samples, rate)
    print(f"{path}\t{start}\t{len(samples) / rate:.2f}\t{text}")


if __name__ == "__main__":
  main()
