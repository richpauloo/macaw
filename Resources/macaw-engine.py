"""Macaw's Python transcription engine: Cohere Transcribe 2.0 Nano through PyTorch on
the GPU (MPS), for Macs where cohere-metal can't run (before macOS 26).

Started by Macaw with `python -I macaw-engine.py`, isolated (see HelperProcess.swift):
no network, no permissions of Macaw's. Offline: it only reads the checkpoint that
scripts/setup-engine.sh downloaded.

Protocol (see SidecarWire.swift):
  in:  u32le header length, JSON header {"id","samples","language","mode"}, float32le samples
  out: one JSON line per request, {"id","text"} or {"id","error"}; first {"ready":true,...}
A malformed request gets {"error": ...} and the helper exits: the stream is out of step.
Never logs or prints dictated text anywhere but the reply.
"""

from __future__ import annotations

import json
import os
import struct
import sys
import time

import numpy as np

SAMPLE_RATE = 16_000
LANGUAGES = frozenset({"ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh"})
MODES = frozenset({"clean", "verbatim"})
MAX_SAMPLES = SAMPLE_RATE * 60 * 20  # 20 minutes; bounds memory
MAX_HEADER = 4096
MAX_ID = 2**53  # exact in a JSON number


class ProtocolError(Exception):
    """A request that breaks the protocol. The stream can't be trusted after it."""


def read_exact(stream, n: int) -> bytes | None:
    """Read exactly n bytes, or None at end of input."""
    buf = bytearray()
    while len(buf) < n:
        chunk = stream.read(n - len(buf))
        if not chunk:
            return None
        buf += chunk
    return bytes(buf)


def parse_header(raw: bytes) -> dict:
    """Validate a request header. Unknown languages mean "detect", unknown modes "clean"."""
    try:
        obj = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError, RecursionError):
        raise ProtocolError("the request header isn't JSON") from None
    if not isinstance(obj, dict):
        raise ProtocolError("the request header isn't a JSON object")
    rid, count = obj.get("id"), obj.get("samples")
    if type(rid) is not int or not 0 <= rid < MAX_ID:
        raise ProtocolError("bad request id")
    if type(count) is not int or not 0 <= count <= MAX_SAMPLES:
        raise ProtocolError("bad sample count")
    language, mode = obj.get("language"), obj.get("mode")
    return {
        "id": rid,
        "samples": count,
        "language": language if isinstance(language, str) and language in LANGUAGES else None,
        "mode": mode if isinstance(mode, str) and mode in MODES else "clean",
    }


def decode_audio(data: bytes) -> np.ndarray:
    """float32le bytes -> finite samples in [-1, 1]."""
    if len(data) % 4:
        raise ProtocolError("audio isn't whole float32 samples")
    audio = np.frombuffer(data, dtype="<f4").astype(np.float32)
    audio = np.nan_to_num(audio, nan=0.0, posinf=1.0, neginf=-1.0)
    np.clip(audio, -1.0, 1.0, out=audio)
    return audio


def read_request(stream) -> tuple[dict, np.ndarray] | None:
    """The next request, or None at end of input. Raises ProtocolError."""
    raw = read_exact(stream, 4)
    if raw is None:
        return None
    (hlen,) = struct.unpack("<I", raw)
    if not 2 <= hlen <= MAX_HEADER:
        raise ProtocolError("bad request header length")
    hraw = read_exact(stream, hlen)
    if hraw is None:
        return None
    header = parse_header(hraw)
    data = read_exact(stream, header["samples"] * 4)
    if data is None:
        return None
    return header, decode_audio(data)


def encode_reply(obj: dict) -> str:
    """One reply line. JSON escapes newlines in strings, so it's always one line."""
    return json.dumps(obj, ensure_ascii=False, allow_nan=False) + "\n"


def transcribe(processor, model, audio: np.ndarray, language: str | None, mode: str) -> str:
    if len(audio) < SAMPLE_RATE // 10:  # under 0.1 s: nothing to hear
        return ""
    try:
        inputs = processor.apply_transcription_request(audio, language=language, transcript_mode=mode)
    except TypeError:
        inputs = processor.apply_transcription_request(audio, language=language)
    inputs = inputs.to(model.device, dtype=model.dtype)
    out = model.generate(**inputs, do_sample=False)
    seqs = getattr(out, "sequences", out)
    text = processor.decode(seqs, skip_special_tokens=True, audio_chunk_index=inputs["audio_chunk_index"])
    return (text[0] if isinstance(text, list) else text).strip()


def main() -> int:
    # Replies go to the real stdout only; anything libraries print goes to stderr.
    reply = os.fdopen(os.dup(1), "w", buffering=1, encoding="utf-8")
    os.dup2(2, 1)
    sys.stdout = sys.stderr

    def send(obj: dict) -> None:
        reply.write(encode_reply(obj))
        reply.flush()

    os.environ["HF_HUB_OFFLINE"] = "1"
    os.environ["TRANSFORMERS_OFFLINE"] = "1"
    os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")

    import torch
    from transformers import AutoModelForSpeechSeq2Seq, AutoProcessor

    model_id = "CohereLabs/cohere-transcribe-2.0-nano"
    revision = os.environ.get("MACAW_REVISION") or None
    device = "mps" if torch.backends.mps.is_available() else "cpu"
    dtype = {"float32": torch.float32, "float16": torch.float16}.get(os.environ.get("MACAW_DTYPE", ""), torch.bfloat16)
    t0 = time.monotonic()
    try:
        processor = AutoProcessor.from_pretrained(model_id, revision=revision, local_files_only=True)
        model = AutoModelForSpeechSeq2Seq.from_pretrained(model_id, revision=revision, dtype=dtype,
                                                          local_files_only=True).to(device).eval()
    except Exception as e:  # noqa: BLE001 - report any load failure to Macaw
        print(f"macaw-engine: could not load the model: {e!r}", file=sys.stderr)
        send({"error": f"could not load the model ({type(e).__name__}); run scripts/setup-engine.sh"})
        return 1
    try:
        processor.feature_extractor.dither = 0.0
    except AttributeError:
        pass
    torch.set_grad_enabled(False)
    # One pass on silence compiles the GPU kernels, so the first dictation is fast.
    transcribe(processor, model, np.zeros(SAMPLE_RATE, np.float32), "en", "clean")
    send({"ready": True, "device": f"{device}/{str(dtype).removeprefix('torch.')}", "model": model_id,
          "load_ms": int((time.monotonic() - t0) * 1000)})

    stdin = sys.stdin.buffer
    while True:
        try:
            request = read_request(stdin)
        except ProtocolError as e:
            send({"error": str(e)})
            return 1
        if request is None:
            return 0
        header, audio = request
        try:
            text = transcribe(processor, model, audio, header["language"], header["mode"])
            send({"id": header["id"], "text": text})
        except Exception as e:  # noqa: BLE001 - report, keep serving
            send({"id": header["id"], "error": type(e).__name__})
            print(f"macaw-engine: request {header['id']} failed: {type(e).__name__}", file=sys.stderr)


if __name__ == "__main__":
    sys.exit(main())
