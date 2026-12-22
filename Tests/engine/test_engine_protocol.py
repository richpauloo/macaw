"""Property tests for the Python engine's request parsing (Resources/macaw-engine.py).

No model, no GPU and no third-party test library: random inputs from a seeded
generator, so a failure names its seed and repeats exactly. Run with the engine's
Python (it has numpy):

    ~/Library/Application\\ Support/macaw/engine/venv/bin/python -I Tests/engine/test_engine_protocol.py

MACAW_PROPERTY_SEED=<n> picks another seed; MACAW_PROPERTY_RUNS=<n> runs more cases.
"""

from __future__ import annotations

import importlib.util
import io
import json
import math
import os
import random
import struct
import sys
import unittest
from pathlib import Path

import numpy as np

sys.dont_write_bytecode = True   # no __pycache__ in Resources/
ROOT = Path(__file__).resolve().parents[2]
_spec = importlib.util.spec_from_file_location("macaw_engine", ROOT / "Resources" / "macaw-engine.py")
engine = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(engine)

SEED = int(os.environ.get("MACAW_PROPERTY_SEED", "20261220"))
RUNS = int(os.environ.get("MACAW_PROPERTY_RUNS", "500"))


def cases(test: unittest.TestCase, runs: int = RUNS):
    """Yield (case number, rng); a failing case is reported with its seed."""
    for i in range(runs):
        rng = random.Random(SEED * 1_000_003 + i)
        with test.subTest(seed=SEED, case=i):
            yield i, rng


def swift_request(rid: int, samples: list[float], language: str = "en", mode: str = "clean") -> bytes:
    """What SidecarWire.request (Swift) sends: sorted-key compact JSON header."""
    header = json.dumps({"id": rid, "language": language, "mode": mode, "samples": len(samples)},
                        sort_keys=True, separators=(",", ":")).encode()
    return struct.pack("<I", len(header)) + header + struct.pack(f"<{len(samples)}f", *samples)


def random_json(rng: random.Random, depth: int = 0):
    kinds = ["int", "float", "str", "bool", "null"] + (["list", "dict"] if depth < 3 else [])
    k = rng.choice(kinds)
    if k == "int":
        return rng.choice([0, 1, -1, 2**31, 2**53, 2**64, rng.randint(-10**6, 10**6)])
    if k == "float":
        return rng.choice([0.5, -1.5, 1e300, rng.uniform(-1e6, 1e6)])
    if k == "str":
        return "".join(chr(rng.randint(0, 0x2FFF)) for _ in range(rng.randint(0, 12)))
    if k == "bool":
        return rng.random() < 0.5
    if k == "null":
        return None
    if k == "list":
        return [random_json(rng, depth + 1) for _ in range(rng.randint(0, 4))]
    return {rng.choice(["id", "samples", "language", "mode", "x"]): random_json(rng, depth + 1)
            for _ in range(rng.randint(0, 5))}


class RoundTrip(unittest.TestCase):
    def test_swift_requests_parse_back_exactly(self):
        for _, rng in cases(self):
            rid = rng.randint(0, 2**40)
            n = rng.choice([0, 1, 1599, 1600, rng.randint(0, 40_000)])
            samples = [rng.uniform(-1, 1) for _ in range(n)]
            lang = rng.choice(sorted(engine.LANGUAGES) + ["auto", "xx"])
            mode = rng.choice(["clean", "verbatim", "loud"])
            got = engine.read_request(io.BytesIO(swift_request(rid, samples, lang, mode)))
            self.assertIsNotNone(got)
            header, audio = got
            self.assertEqual(header["id"], rid)
            self.assertEqual(header["samples"], n)
            self.assertEqual(header["language"], lang if lang in engine.LANGUAGES else None)
            self.assertEqual(header["mode"], mode if mode in engine.MODES else "clean")
            np.testing.assert_array_equal(audio, np.array(samples, dtype=np.float32))

    def test_back_to_back_requests_stay_in_step(self):
        for _, rng in cases(self, RUNS // 5):
            reqs = [(rng.randint(0, 10**6), [rng.uniform(-1, 1) for _ in range(rng.randint(0, 3000))])
                    for _ in range(rng.randint(1, 6))]
            stream = io.BytesIO(b"".join(swift_request(r, s) for r, s in reqs))
            for rid, samples in reqs:
                header, audio = engine.read_request(stream)
                self.assertEqual(header["id"], rid)
                self.assertEqual(len(audio), len(samples))
            self.assertIsNone(engine.read_request(stream))


class Robustness(unittest.TestCase):
    def test_random_bytes_never_crash(self):
        """Garbage in: a request, end of input, or ProtocolError; nothing else."""
        for _, rng in cases(self):
            n = rng.choice([0, 1, 3, 4, 8, rng.randint(0, 600)])
            data = bytes(rng.getrandbits(8) for _ in range(n))
            if rng.random() < 0.5 and n >= 4:   # a plausible header length now and then
                data = struct.pack("<I", rng.randint(0, 64)) + data[4:]
            try:
                got = engine.read_request(io.BytesIO(data))
            except engine.ProtocolError:
                continue
            if got is not None:
                header, audio = got
                self.assertEqual(len(audio), header["samples"])

    def test_random_headers_are_validated(self):
        for _, rng in cases(self):
            obj = random_json(rng)
            if isinstance(obj, dict) and rng.random() < 0.5:
                obj.setdefault("id", rng.randint(0, 100))
                obj.setdefault("samples", rng.randint(0, 100))
            raw = json.dumps(obj).encode()
            try:
                h = engine.parse_header(raw)
            except engine.ProtocolError:
                continue
            self.assertIs(type(h["id"]), int)
            self.assertTrue(0 <= h["id"] < engine.MAX_ID)
            self.assertIs(type(h["samples"]), int)
            self.assertTrue(0 <= h["samples"] <= engine.MAX_SAMPLES)
            self.assertTrue(h["language"] is None or h["language"] in engine.LANGUAGES)
            self.assertIn(h["mode"], engine.MODES)

    def test_booleans_and_floats_are_not_ids_or_counts(self):
        for bad in [True, False, 1.0, "1", None, -1, 2**53, [1]]:
            with self.assertRaises(engine.ProtocolError):
                engine.parse_header(json.dumps({"id": bad, "samples": 0}).encode())
            with self.assertRaises(engine.ProtocolError):
                engine.parse_header(json.dumps({"id": 1, "samples": bad}).encode())
        with self.assertRaises(engine.ProtocolError):
            engine.parse_header(json.dumps({"id": 1, "samples": engine.MAX_SAMPLES + 1}).encode())

    def test_unhashable_language_and_mode_are_safe(self):
        h = engine.parse_header(json.dumps({"id": 1, "samples": 0, "language": [], "mode": {}}).encode())
        self.assertEqual((h["language"], h["mode"]), (None, "clean"))

    def test_deeply_nested_header_is_rejected_not_crashing(self):
        raw = b"[" * 3000 + b"]" * 3000
        with self.assertRaises(engine.ProtocolError):
            engine.parse_header(raw)

    def test_header_length_bounds(self):
        for hlen in [0, 1, engine.MAX_HEADER + 1, 2**32 - 1]:
            with self.assertRaises(engine.ProtocolError):
                engine.read_request(io.BytesIO(struct.pack("<I", hlen) + b"{}" * 10))

    def test_truncated_input_is_end_of_input(self):
        for _, rng in cases(self, RUNS // 5):
            full = swift_request(rng.randint(0, 99), [0.25] * rng.randint(1, 500))
            cut = rng.randint(0, len(full) - 1)
            self.assertIsNone(engine.read_request(io.BytesIO(full[:cut])))


class Audio(unittest.TestCase):
    def test_decoded_audio_is_finite_and_in_range(self):
        specials = [math.nan, math.inf, -math.inf, 1e30, -1e30, 5.0, -5.0, 0.0, -0.0]
        for _, rng in cases(self):
            vals = [rng.choice(specials) if rng.random() < 0.3 else rng.uniform(-2, 2)
                    for _ in range(rng.randint(0, 2000))]
            audio = engine.decode_audio(struct.pack(f"<{len(vals)}f", *vals))
            self.assertEqual(audio.dtype, np.float32)
            self.assertEqual(len(audio), len(vals))
            self.assertTrue(np.all(np.isfinite(audio)))
            self.assertTrue(np.all(np.abs(audio) <= 1.0))
            for v, a in zip(vals, audio):
                if math.isfinite(v) and abs(v) <= 1:
                    self.assertEqual(a, np.float32(v))

    def test_partial_sample_is_rejected(self):
        with self.assertRaises(engine.ProtocolError):
            engine.decode_audio(b"\x00\x00\x00")


class Replies(unittest.TestCase):
    def test_every_reply_is_one_line_of_json(self):
        for _, rng in cases(self):
            text = "".join(chr(rng.choice([rng.randint(0, 0x7F), rng.randint(0, 0x10FFFF)]))
                           for _ in range(rng.randint(0, 40)))
            text = text.encode("utf-8", "replace").decode("utf-8", "replace")
            text = "".join(c for c in text if not 0xD800 <= ord(c) <= 0xDFFF)
            line = engine.encode_reply({"id": rng.randint(0, 99), "text": text})
            self.assertTrue(line.endswith("\n"))
            self.assertEqual(line.count("\n"), 1)
            self.assertEqual(json.loads(line)["text"], text)


if __name__ == "__main__":
    print(f"property seed {SEED}, {RUNS} cases per property", file=sys.stderr)
    unittest.main(verbosity=1)
