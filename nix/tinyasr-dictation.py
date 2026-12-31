#!/usr/bin/env python3
"""Record, transcribe, copy, and type a short TinyASR dictation."""

from __future__ import annotations

import argparse
import array
import ctypes
import json
import os
import signal
import subprocess
import sys
import tempfile
import time
import unicodedata
from pathlib import Path
from typing import Any


SAMPLE_RATE = 16_000
CHANNELS = 1
BYTES_PER_SAMPLE = 2
LID_LIMIT_SAMPLES = SAMPLE_RATE * 30
TRANSCRIPTION_CHUNK_SAMPLES = SAMPLE_RATE * 4
PASTE_KEY_EVENTS = ("29:1", "47:1", "47:0", "29:0")
STOP_REQUESTED = False
CANCEL_REQUESTED = False


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Record a TinyASR dictation and type it into the focused Wayland application."
    )
    parser.add_argument("--library", type=Path, required=True)
    parser.add_argument("--model-en", type=Path, required=True)
    parser.add_argument("--model-vi", type=Path, required=True)
    parser.add_argument("--vad", type=Path, required=True)
    parser.add_argument("--lid", type=Path, required=True)
    parser.add_argument(
        "--language",
        choices=("auto", "en", "vi"),
        default=os.environ.get("TINYASR_LANGUAGE", "auto"),
        help="Recognition language; auto detects English or Vietnamese (default: auto).",
    )
    parser.add_argument("--threads", type=int, default=4)
    parser.add_argument("--copy-only", action="store_true")
    parser.add_argument("--no-type", action="store_true")
    return parser.parse_args()


def command(name: str) -> str:
    value = os.environ.get(name)
    if value:
        return value
    raise RuntimeError(f"Missing packaged command path: {name}")


def start_recording(path: Path) -> subprocess.Popen[bytes]:
    return subprocess.Popen(
        [
            command("TINYASR_ARECORD"),
            "-q",
            "-t",
            "raw",
            "-f",
            "S16_LE",
            "-r",
            str(SAMPLE_RATE),
            "-c",
            str(CHANNELS),
            str(path),
        ],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
    )


def stop_recording(process: subprocess.Popen[bytes]) -> None:
    requested_stop = process.poll() is None
    if requested_stop:
        process.send_signal(signal.SIGINT)

    try:
        _, stderr = process.communicate(timeout=3)
    except subprocess.TimeoutExpired:
        process.kill()
        _, stderr = process.communicate()

    expected_statuses = {0}
    if requested_stop:
        expected_statuses.update({1, -signal.SIGINT})
    if process.returncode not in expected_statuses:
        detail = stderr.decode("utf-8", errors="replace").strip()
        suffix = f": {detail}" if detail else ""
        raise RuntimeError(f"arecord failed with exit status {process.returncode}{suffix}")


def request_stop(_signum: int, _frame: Any) -> None:
    global STOP_REQUESTED
    STOP_REQUESTED = True


def request_cancel(_signum: int, _frame: Any) -> None:
    global STOP_REQUESTED, CANCEL_REQUESTED
    STOP_REQUESTED = True
    CANCEL_REQUESTED = True


def wait_for_stop() -> None:
    while not STOP_REQUESTED:
        signal.pause()


def notify(title: str, body: str) -> None:
    notify_command = os.environ.get("TINYASR_NOTIFY")
    if not notify_command:
        return
    try:
        subprocess.run(
            [notify_command, "--app-name=TinyASR", "--expire-time=2500", title, body],
            check=False,
        )
    except OSError:
        pass


def read_pcm(path: Path) -> array.array[int]:
    data = path.read_bytes()
    if len(data) % BYTES_PER_SAMPLE:
        data = data[:-1]
    samples = array.array("h")
    samples.frombytes(data)
    if sys.byteorder != "little":
        samples.byteswap()
    return samples


def float_buffer(samples: array.array[int]) -> tuple[array.array[float], Any]:
    values = array.array("f", (sample / 32768.0 for sample in samples))
    pointer = (ctypes.c_float * len(values)).from_buffer(values)
    return values, pointer


def configure_library(library: ctypes.CDLL) -> None:
    c_void_p = ctypes.c_void_p
    c_size_t = ctypes.c_size_t
    c_char_p = ctypes.c_char_p
    c_uint32 = ctypes.c_uint32
    c_uint8_p = ctypes.POINTER(ctypes.c_uint8)
    c_float_p = ctypes.POINTER(ctypes.c_float)
    library.tinyasr_load_file.argtypes = [c_char_p, c_char_p, c_char_p, c_size_t]
    library.tinyasr_load_file.restype = c_void_p
    library.tinyasr_free.argtypes = [c_void_p]
    library.tinyasr_set_threads.argtypes = [c_void_p, c_uint32]
    library.tinyasr_file_new.argtypes = [c_void_p, c_char_p, c_uint32, c_char_p, c_size_t]
    library.tinyasr_file_new.restype = c_void_p
    library.tinyasr_file_push.argtypes = [c_void_p, c_float_p, c_size_t]
    library.tinyasr_file_finish.argtypes = [c_void_p]
    library.tinyasr_file_next.argtypes = [c_void_p]
    library.tinyasr_file_next.restype = c_char_p
    library.tinyasr_file_free.argtypes = [c_void_p]
    library.tinylid_load.argtypes = [c_uint8_p, c_size_t]
    library.tinylid_load.restype = c_void_p
    library.tinylid_free.argtypes = [c_void_p]
    library.tinylid_set_threads.argtypes = [c_void_p, c_uint32]
    library.tinylid_set_vad.argtypes = [c_void_p, c_uint8_p, c_size_t]
    library.tinylid_set_vad.restype = ctypes.c_int32
    library.tinylid_detect.argtypes = [c_void_p, c_float_p, c_size_t, c_char_p, c_char_p, c_size_t, ctypes.POINTER(ctypes.c_float)]
    library.tinylid_detect.restype = ctypes.c_int32


def load_bytes(path: Path) -> tuple[Any, int]:
    data = path.read_bytes()
    buffer = (ctypes.c_uint8 * len(data)).from_buffer_copy(data)
    return buffer, len(data)


def detect_language(library: ctypes.CDLL, samples: array.array[int], lid_path: Path, vad_path: Path, threads: int) -> str:
    lid_bytes, lid_length = load_bytes(lid_path)
    vad_bytes, vad_length = load_bytes(vad_path)
    lid = library.tinylid_load(lid_bytes, lid_length)
    if not lid:
        raise RuntimeError(f"TinyASR could not load language-identification model: {lid_path}")
    try:
        if library.tinylid_set_vad(lid, vad_bytes, vad_length) != 0:
            raise RuntimeError("TinyASR could not configure voice activity detection")
        library.tinylid_set_threads(lid, max(1, min(threads, 4)))
        speech = samples[:LID_LIMIT_SAMPLES]
        values, audio = float_buffer(speech)
        language = ctypes.create_string_buffer(32)
        probability = ctypes.c_float()
        result = library.tinylid_detect(lid, audio, len(speech), b"en,vi", language, len(language), ctypes.byref(probability))
        detected = language.value.decode("utf-8", errors="replace")
        if result < 0:
            raise RuntimeError("TinyASR language detection failed")
        if result == 0:
            raise RuntimeError("TinyASR detected no speech")
        if detected not in {"en", "vi"}:
            raise RuntimeError(f"TinyASR detected unsupported language: {detected}")
        return detected
    finally:
        library.tinylid_free(lid)


def transcribe(library: ctypes.CDLL, samples: array.array[int], model_path: Path, vad_path: Path, language: str, threads: int) -> str:
    error = ctypes.create_string_buffer(512)
    models = library.tinyasr_load_file(os.fsencode(model_path), os.fsencode(vad_path), error, len(error))
    if not models:
        reason = error.value.decode("utf-8", errors="replace")
        raise RuntimeError(f"TinyASR could not load the model: {reason}")
    try:
        library.tinyasr_set_threads(models, max(1, min(threads, 8)))
        file_error = ctypes.create_string_buffer(512)
        recording = library.tinyasr_file_new(models, language.encode("utf-8"), 4, file_error, len(file_error))
        if not recording:
            reason = file_error.value.decode("utf-8", errors="replace")
            raise RuntimeError(f"TinyASR could not start recognition: {reason}")
        try:
            pieces: list[dict[str, Any]] = []
            for offset in range(0, len(samples), TRANSCRIPTION_CHUNK_SAMPLES):
                chunk = samples[offset : offset + TRANSCRIPTION_CHUNK_SAMPLES]
                values, audio = float_buffer(chunk)
                library.tinyasr_file_push(recording, audio, len(chunk))
                pieces.extend(drain_pieces(library, recording))
            library.tinyasr_file_finish(recording)
            pieces.extend(drain_pieces(library, recording))
            parts: list[str] = []
            for piece in pieces:
                word = piece.get("text")
                if not isinstance(word, str) or not word:
                    continue
                if parts and not piece.get("join", False):
                    parts.append(" ")
                parts.append(word)
            return "".join(parts).strip()
        finally:
            library.tinyasr_file_free(recording)
    finally:
        library.tinyasr_free(models)


def drain_pieces(library: ctypes.CDLL, recording: ctypes.c_void_p) -> list[dict[str, Any]]:
    pieces: list[dict[str, Any]] = []
    while True:
        payload = library.tinyasr_file_next(recording)
        if not payload:
            return pieces
        decoded = json.loads(payload.decode("utf-8"))
        if isinstance(decoded, list):
            pieces.extend(item for item in decoded if isinstance(item, dict))


def clean_transcript(text: str) -> str:
    normalized = unicodedata.normalize("NFC", text).replace("▁", "")
    normalized = "".join(character for character in normalized if character in "\n\t" or unicodedata.category(character) not in {"Cc", "Cf"})
    return " ".join(normalized.split())


def type_into_focused_app(text: str) -> tuple[bool, str]:
    direct = subprocess.run([command("TINYASR_WTYPE"), text], capture_output=True, text=True, check=False)
    if direct.returncode == 0:
        return True, ""
    time.sleep(0.25)
    paste = subprocess.run([command("TINYASR_YDOTOOL"), "key", "--key-delay=20", *PASTE_KEY_EVENTS], capture_output=True, text=True, check=False)
    if paste.returncode == 0:
        return True, ""
    detail = direct.stderr.strip() or paste.stderr.strip()
    return False, detail


def copy_and_type(text: str, copy_only: bool, no_type: bool) -> None:
    text = clean_transcript(text)
    subprocess.run([command("TINYASR_WL_COPY"), "--type", "text/plain"], input=text.encode("utf-8"), check=True)
    if not copy_only and not no_type:
        typed, detail = type_into_focused_app(text)
        if not typed:
            message = "TinyASR copied the text, but inserting it into the focused app failed."
            notify("Text copied", detail or "Paste it manually with Ctrl+V.")
            print(message, file=sys.stderr)
            if detail:
                print(f"text insertion: {detail}", file=sys.stderr)


def main() -> int:
    global CANCEL_REQUESTED, STOP_REQUESTED
    STOP_REQUESTED = False
    CANCEL_REQUESTED = False
    signal.signal(signal.SIGUSR1, request_stop)
    signal.signal(signal.SIGUSR2, request_cancel)
    args = parse_args()
    if args.threads < 1:
        raise RuntimeError("--threads must be positive")
    runtime_dir = os.environ.get("XDG_RUNTIME_DIR")
    temporary_parent = runtime_dir if runtime_dir and Path(runtime_dir).is_dir() else None
    with tempfile.TemporaryDirectory(prefix="tinyasr-dictation-", dir=temporary_parent) as directory:
        recording_path = Path(directory) / "recording.pcm"
        recorder = start_recording(recording_path)
        try:
            wait_for_stop()
        except KeyboardInterrupt:
            return 0
        finally:
            stop_recording(recorder)
        if CANCEL_REQUESTED:
            notify("Recording discarded", "TinyASR did not insert any text.")
            return 0
        if not recording_path.exists() or recording_path.stat().st_size == 0:
            notify("No recording", "TinyASR captured no audio.")
            return 0
        samples = read_pcm(recording_path)
        if not samples:
            notify("No recording", "TinyASR captured no audio samples.")
            return 0
        notify("Transcribing", "TinyASR is processing the recording…")
        library = ctypes.CDLL(str(args.library))
        configure_library(library)
        language = args.language
        if language == "auto":
            language = detect_language(library, samples, args.lid, args.vad, args.threads)
        model_path = args.model_en if language == "en" else args.model_vi
        text = transcribe(library, samples, model_path, args.vad, language, args.threads)
        if not text:
            notify("No speech recognized", "Try speaking closer to the microphone.")
            print("TinyASR recognized no speech.", file=sys.stderr)
            return 1
        text = clean_transcript(text)
        if not text:
            notify("No speech recognized", "TinyASR produced no usable text.")
            print("TinyASR produced no usable text.", file=sys.stderr)
            return 1
        copy_and_type(text, args.copy_only, args.no_type)
        notify("Text inserted", text[:200])
        return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except KeyboardInterrupt:
        raise SystemExit(130)
    except (OSError, RuntimeError, subprocess.SubprocessError) as error:
        notify("TinyASR failed", str(error))
        print(f"tinyasr-dictation: {error}", file=sys.stderr)
        raise SystemExit(1)
