#!/usr/bin/env python3
"""
PSController server (Windows) - USB only
========================================

The iPhone app is the TCP *server* (NWListener on ports 5005 and 5006).
This script:

  1. starts two `pymobiledevice3 usbmux forward` tunnels (hidden windows):
         127.0.0.1:5005  ->  iPhone:5005   (control)
         127.0.0.1:5006  ->  iPhone:5006   (audio)
  2. connects to 127.0.0.1:5005 as a TCP client (TCP_NODELAY), reads the
     controller state sent by the phone and feeds a virtual gamepad (ViGEmBus),
  3. connects to 127.0.0.1:5006 (TCP_NODELAY, SO_SNDBUF=4096) and streams the
     PC audio (WASAPI loopback) to the phone.

Everything reconnects automatically when the cable is unplugged / replugged or
the app is reopened.

Requirements
------------
* Windows 10/11, ViGEmBus driver (vgamepad offers to install it)
* Apple USB driver: install iTunes or the "Apple Devices" app (Microsoft Store)
* pip install -r requirements.txt
* iPhone: cable connected, "Trust This Computer" accepted, app open in the
  foreground (iOS suspends listening sockets in the background)

Wire protocol (all little-endian) - identical packets as before, but carried
over TCP streams, so the receiver frames them by length:

Phone -> PC on the control connection (port 5005). Both packet kinds start
with magic 0xD4 followed by the type byte, so the stream can be re-synchronised:

  INPUT packet, 20 bytes, struct "<BBHHBBhhhhBBH":
    u8 magic=0xD4 | u8 type=0x01 | u16 seq | u16 buttons | u8 dpad | u8 flags
    i16 lx, ly, rx, ry (positive Y = up) | u8 l2, r2 | u16 checksum
    checksum = sum(bytes[0:18]) & 0xFFFF ; flags bit0 = release everything

  CONTROL packet, 4 bytes, struct "<BBBB":
    u8 magic=0xD4 | u8 type=0x02 | u8 audio_on | u8 reserved

PC -> Phone on the audio connection (port 5006), exactly 964 bytes per frame:
    u8 magic=0xA1 | u8 format=0x01 (48 kHz, stereo, s16le) | u16 seq
    + 960 bytes PCM (240 frames = 5 ms)

Notes
-----
* DualShock 4 reports use 8-bit sticks/triggers (--mode x360 keeps 16 bit).
* vgamepad does not expose DS4 gyro / touchpad coordinates.
* TCP is ordered and reliable: the sender drops whole stale audio frames
  instead of letting latency build up behind a slow link.
"""

from __future__ import annotations

import argparse
import collections
import ctypes
import logging
import select
import shlex
import socket
import struct
import subprocess
import sys
import threading
import time
from dataclasses import dataclass
from typing import Callable, List, Optional

import numpy as np

LOG = logging.getLogger("psctl")

# --------------------------------------------------------------------------
# Protocol constants
# --------------------------------------------------------------------------
LOCALHOST = "127.0.0.1"
CONTROL_PORT = 5005
AUDIO_PORT = 5006

MAGIC_CONTROL = 0xD4
MSG_INPUT = 0x01
MSG_CONTROL = 0x02

INPUT_STRUCT = struct.Struct("<BBHHBBhhhhBBH")
CONTROL_STRUCT = struct.Struct("<BBBB")
assert INPUT_STRUCT.size == 20, "input packet must be exactly 20 bytes"
assert CONTROL_STRUCT.size == 4

FLAG_NEUTRAL = 0x01

MAGIC_AUDIO = 0xA1
AUDIO_FORMAT_48K_STEREO_S16 = 0x01
AUDIO_HEADER = struct.Struct("<BBH")
AUDIO_RATE = 48000
AUDIO_CHANNELS = 2
FRAME_SAMPLES = 240                                   # 5 ms @ 48 kHz
PCM_BYTES = FRAME_SAMPLES * AUDIO_CHANNELS * 2        # 960
AUDIO_FRAME_BYTES = AUDIO_HEADER.size + PCM_BYTES     # 964
assert AUDIO_FRAME_BYTES == 964

# Button bits (phone -> PC)
BTN_SQUARE = 1 << 0
BTN_CROSS = 1 << 1
BTN_CIRCLE = 1 << 2
BTN_TRIANGLE = 1 << 3
BTN_L1 = 1 << 4
BTN_R1 = 1 << 5
BTN_L2 = 1 << 6
BTN_R2 = 1 << 7
BTN_SHARE = 1 << 8
BTN_OPTIONS = 1 << 9
BTN_L3 = 1 << 10
BTN_R3 = 1 << 11
BTN_PS = 1 << 12
BTN_TOUCHPAD = 1 << 13

DPAD_UP = 1
DPAD_RIGHT = 2
DPAD_DOWN = 4
DPAD_LEFT = 8

TRIGGER_DIGITAL_THRESHOLD = 32      # analog value at which the digital L2/R2 bit is set
UNSTICK_AFTER_S = 5.0               # restart tunnels if the phone stays unreachable this long


# --------------------------------------------------------------------------
# Windows tuning
# --------------------------------------------------------------------------
def boost_process() -> None:
    """1 ms timer resolution and high process priority (Windows only)."""
    if sys.platform != "win32":
        return
    try:
        ctypes.windll.winmm.timeBeginPeriod(1)
        kernel32 = ctypes.windll.kernel32
        kernel32.SetPriorityClass(kernel32.GetCurrentProcess(), 0x00000080)  # HIGH_PRIORITY_CLASS
    except Exception as exc:  # pragma: no cover
        LOG.debug("boost_process failed: %s", exc)


def boost_thread() -> None:
    if sys.platform != "win32":
        return
    try:
        kernel32 = ctypes.windll.kernel32
        kernel32.SetThreadPriority(kernel32.GetCurrentThread(), 2)  # THREAD_PRIORITY_HIGHEST
    except Exception as exc:  # pragma: no cover
        LOG.debug("boost_thread failed: %s", exc)


# --------------------------------------------------------------------------
# Pad state + helpers
# --------------------------------------------------------------------------
@dataclass
class PadState:
    buttons: int = 0
    dpad: int = 0
    lx: int = 0
    ly: int = 0
    rx: int = 0
    ry: int = 0
    l2: int = 0
    r2: int = 0


def normalize_dpad(mask: int) -> int:
    """Cancel opposite directions (up+down, left+right)."""
    mask &= 0x0F
    if (mask & DPAD_UP) and (mask & DPAD_DOWN):
        mask &= ~(DPAD_UP | DPAD_DOWN)
    if (mask & DPAD_LEFT) and (mask & DPAD_RIGHT):
        mask &= ~(DPAD_LEFT | DPAD_RIGHT)
    return mask & 0x0F


def i16_to_u8(v: int) -> int:
    """-32768..32767 -> 0..255 (0 -> 128)."""
    return (v + 32768) >> 8


def i16_to_u8_inverted(v: int) -> int:
    """Same but inverted (DS4: 0 = up, 255 = down)."""
    inv = 32767 if v == -32768 else -v
    return (inv + 32768) >> 8


# --------------------------------------------------------------------------
# Virtual gamepad backends
# --------------------------------------------------------------------------
class PadBackend:
    """Serialises driver access and skips updates when nothing changed."""

    name = "base"

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._last_key: Optional[tuple] = None

    def apply(self, s: PadState) -> None:
        key = (s.buttons, s.dpad, s.lx, s.ly, s.rx, s.ry, s.l2, s.r2)
        with self._lock:
            if key == self._last_key:
                return
            self._last_key = key
            self._write(s)

    def neutral(self) -> None:
        with self._lock:
            self._last_key = None
            self._write(PadState())

    def close(self) -> None:
        pass

    def _write(self, s: PadState) -> None:  # pragma: no cover
        raise NotImplementedError


class DS4Backend(PadBackend):
    name = "DualShock 4 (VDS4Gamepad)"

    def __init__(self) -> None:
        super().__init__()
        import vgamepad as vg

        self.pad = vg.VDS4Gamepad()
        B = vg.DS4_BUTTONS
        S = vg.DS4_SPECIAL_BUTTONS
        D = vg.DS4_DPAD_DIRECTIONS

        self._buttons = [
            (BTN_SQUARE, B.DS4_BUTTON_SQUARE),
            (BTN_CROSS, B.DS4_BUTTON_CROSS),
            (BTN_CIRCLE, B.DS4_BUTTON_CIRCLE),
            (BTN_TRIANGLE, B.DS4_BUTTON_TRIANGLE),
            (BTN_L1, B.DS4_BUTTON_SHOULDER_LEFT),
            (BTN_R1, B.DS4_BUTTON_SHOULDER_RIGHT),
            (BTN_L2, B.DS4_BUTTON_TRIGGER_LEFT),
            (BTN_R2, B.DS4_BUTTON_TRIGGER_RIGHT),
            (BTN_SHARE, B.DS4_BUTTON_SHARE),
            (BTN_OPTIONS, B.DS4_BUTTON_OPTIONS),
            (BTN_L3, B.DS4_BUTTON_THUMB_LEFT),
            (BTN_R3, B.DS4_BUTTON_THUMB_RIGHT),
        ]
        self._special = [
            (BTN_PS, S.DS4_SPECIAL_BUTTON_PS),
            (BTN_TOUCHPAD, S.DS4_SPECIAL_BUTTON_TOUCHPAD),
        ]
        self._dpad_map = {
            0: D.DS4_BUTTON_DPAD_NONE,
            DPAD_UP: D.DS4_BUTTON_DPAD_NORTH,
            DPAD_UP | DPAD_RIGHT: D.DS4_BUTTON_DPAD_NORTHEAST,
            DPAD_RIGHT: D.DS4_BUTTON_DPAD_EAST,
            DPAD_DOWN | DPAD_RIGHT: D.DS4_BUTTON_DPAD_SOUTHEAST,
            DPAD_DOWN: D.DS4_BUTTON_DPAD_SOUTH,
            DPAD_DOWN | DPAD_LEFT: D.DS4_BUTTON_DPAD_SOUTHWEST,
            DPAD_LEFT: D.DS4_BUTTON_DPAD_WEST,
            DPAD_UP | DPAD_LEFT: D.DS4_BUTTON_DPAD_NORTHWEST,
        }
        self._none = D.DS4_BUTTON_DPAD_NONE
        self._prev_buttons = 0
        self._prev_dpad = None
        self._write(PadState())

    def _write(self, s: PadState) -> None:
        pad = self.pad
        buttons = s.buttons
        l2, r2 = s.l2, s.r2

        # Keep digital and analog trigger representations consistent.
        if (buttons & BTN_L2) and l2 == 0:
            l2 = 255
        if (buttons & BTN_R2) and r2 == 0:
            r2 = 255
        if l2 >= TRIGGER_DIGITAL_THRESHOLD:
            buttons |= BTN_L2
        if r2 >= TRIGGER_DIGITAL_THRESHOLD:
            buttons |= BTN_R2

        changed = buttons ^ self._prev_buttons
        if changed:
            for bit, btn in self._buttons:
                if changed & bit:
                    if buttons & bit:
                        pad.press_button(button=btn)
                    else:
                        pad.release_button(button=btn)
            for bit, sbtn in self._special:
                if changed & bit:
                    if buttons & bit:
                        pad.press_special_button(special_button=sbtn)
                    else:
                        pad.release_special_button(special_button=sbtn)
            self._prev_buttons = buttons

        dpad = normalize_dpad(s.dpad)
        if dpad != self._prev_dpad:
            pad.directional_pad(direction=self._dpad_map.get(dpad, self._none))
            self._prev_dpad = dpad

        pad.left_joystick(x_value=i16_to_u8(s.lx), y_value=i16_to_u8_inverted(s.ly))
        pad.right_joystick(x_value=i16_to_u8(s.rx), y_value=i16_to_u8_inverted(s.ry))
        pad.left_trigger(value=l2)
        pad.right_trigger(value=r2)
        pad.update()

    def close(self) -> None:
        self.pad = None


class X360Backend(PadBackend):
    name = "Xbox 360 (VX360Gamepad, 16-bit sticks)"

    _DPAD_SHIFT = 16

    def __init__(self) -> None:
        super().__init__()
        import vgamepad as vg

        self.pad = vg.VX360Gamepad()
        X = vg.XUSB_BUTTON
        up = DPAD_UP << self._DPAD_SHIFT
        right = DPAD_RIGHT << self._DPAD_SHIFT
        down = DPAD_DOWN << self._DPAD_SHIFT
        left = DPAD_LEFT << self._DPAD_SHIFT
        self._buttons = [
            (BTN_CROSS, X.XUSB_GAMEPAD_A),
            (BTN_CIRCLE, X.XUSB_GAMEPAD_B),
            (BTN_SQUARE, X.XUSB_GAMEPAD_X),
            (BTN_TRIANGLE, X.XUSB_GAMEPAD_Y),
            (BTN_L1, X.XUSB_GAMEPAD_LEFT_SHOULDER),
            (BTN_R1, X.XUSB_GAMEPAD_RIGHT_SHOULDER),
            (BTN_SHARE, X.XUSB_GAMEPAD_BACK),
            (BTN_OPTIONS, X.XUSB_GAMEPAD_START),
            (BTN_L3, X.XUSB_GAMEPAD_LEFT_THUMB),
            (BTN_R3, X.XUSB_GAMEPAD_RIGHT_THUMB),
            (BTN_PS, X.XUSB_GAMEPAD_GUIDE),
            (up, X.XUSB_GAMEPAD_DPAD_UP),
            (right, X.XUSB_GAMEPAD_DPAD_RIGHT),
            (down, X.XUSB_GAMEPAD_DPAD_DOWN),
            (left, X.XUSB_GAMEPAD_DPAD_LEFT),
        ]
        self._prev_combined = 0
        self._write(PadState())

    def _write(self, s: PadState) -> None:
        pad = self.pad
        l2, r2 = s.l2, s.r2
        if (s.buttons & BTN_L2) and l2 == 0:
            l2 = 255
        if (s.buttons & BTN_R2) and r2 == 0:
            r2 = 255

        combined = (s.buttons & ~(BTN_L2 | BTN_R2 | BTN_TOUCHPAD)) | (
            normalize_dpad(s.dpad) << self._DPAD_SHIFT
        )
        changed = combined ^ self._prev_combined
        if changed:
            for bit, btn in self._buttons:
                if changed & bit:
                    if combined & bit:
                        pad.press_button(button=btn)
                    else:
                        pad.release_button(button=btn)
            self._prev_combined = combined

        pad.left_joystick(x_value=s.lx, y_value=s.ly)
        pad.right_joystick(x_value=s.rx, y_value=s.ry)
        pad.left_trigger(value=l2)
        pad.right_trigger(value=r2)
        pad.update()

    def close(self) -> None:
        self.pad = None


# --------------------------------------------------------------------------
# Audio helpers: WASAPI loopback -> 48 kHz stereo s16
# --------------------------------------------------------------------------
class LinearResampler:
    """Stateful linear resampler (keeps phase across blocks, no boundary clicks)."""

    def __init__(self, in_rate: int, out_rate: int, channels: int = 2) -> None:
        self.step = in_rate / out_rate
        self.pos = 0.0
        self.tail = np.zeros((0, channels), dtype=np.float32)
        self.channels = channels

    def process(self, block: np.ndarray) -> np.ndarray:
        data = np.concatenate([self.tail, block.astype(np.float32, copy=False)], axis=0)
        n = len(data)
        span = n - 1 - self.pos
        if n < 2 or span <= 0:
            self.tail = data
            return np.zeros((0, self.channels), dtype=np.float32)
        count = int(np.ceil(span / self.step))
        idx = self.pos + np.arange(count, dtype=np.float64) * self.step
        i0 = np.minimum(idx.astype(np.int64), n - 2)
        frac = (idx - i0).astype(np.float32)[:, None]
        out = data[i0] * (1.0 - frac) + data[i0 + 1] * frac
        next_pos = self.pos + count * self.step
        drop = int(next_pos)
        self.tail = data[drop:]
        self.pos = next_pos - drop
        return out


def to_stereo(x: np.ndarray, ch: int) -> np.ndarray:
    """x: float32 (frames, ch) -> (frames, 2)."""
    if ch == 1:
        return np.repeat(x, 2, axis=1)
    if ch == 2:
        return x
    left = x[:, 0].copy()
    right = x[:, 1].copy()
    if ch >= 6:  # FL FR FC LFE BL BR [SL SR]
        centre = x[:, 2] * 0.707
        left += centre + x[:, 4] * 0.707
        right += centre + x[:, 5] * 0.707
        if ch >= 8:
            left += x[:, 6] * 0.707
            right += x[:, 7] * 0.707
    return np.stack([left, right], axis=1)


# --------------------------------------------------------------------------
# TCP audio streamer (PC is the TCP client, iPhone is the server on :5006)
# --------------------------------------------------------------------------
class TcpAudioStreamer:
    """
    Two threads:
      * capture  - PortAudio callback: converts loopback audio into 964-byte
                   frames and queues them (never blocks the audio callback).
      * sender   - owns the TCP connection, reconnects, sends queued frames.

    `pending` holds complete frames only. When more than FLUSH_AT frames are
    waiting (link stalled), the whole backlog is dropped so the audio never
    lags behind. Frame boundaries are preserved, so the stream stays aligned.
    """

    FLUSH_AT = 3
    SEND_TIMEOUT_S = 1.0

    def __init__(self, host: str, port: int, device_name: Optional[str] = None) -> None:
        self.host = host
        self.port = port
        self.device_name = device_name
        self.enabled = True
        self.seq = 0
        self.flushes = 0
        self.frames_sent = 0

        self.pending: "collections.deque[bytes]" = collections.deque()
        self._cond = threading.Condition()
        self._acc = bytearray()          # PCM bytes not yet forming a whole frame
        self._sock: Optional[socket.socket] = None
        self._announced = False
        self.stop_event = threading.Event()
        self._capture_thread = threading.Thread(target=self._capture_run, name="audio-capture", daemon=True)
        self._sender_thread = threading.Thread(target=self._sender_run, name="audio-send", daemon=True)

    # -- public API ------------------------------------------------------
    def start(self) -> None:
        self._capture_thread.start()
        self._sender_thread.start()

    def stop(self) -> None:
        self.stop_event.set()
        with self._cond:
            self._cond.notify_all()
        self._disconnect()
        self._capture_thread.join(timeout=2.0)
        self._sender_thread.join(timeout=2.0)

    def set_enabled(self, enabled: bool) -> None:
        if enabled != self.enabled:
            self.enabled = enabled
            LOG.info("Audio streaming %s", "ON" if enabled else "OFF")
            if not enabled:
                with self._cond:
                    self.pending.clear()

    # -- TCP side --------------------------------------------------------
    def _try_connect(self) -> None:
        try:
            s = socket.create_connection((self.host, self.port), timeout=1.0)
        except OSError:
            self.stop_event.wait(0.5)
            return
        try:
            s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            s.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 4096)
            s.settimeout(self.SEND_TIMEOUT_S)
        except OSError:
            s.close()
            return
        self._announced = False
        self._sock = s
        LOG.debug("Audio tunnel connected")

    def _disconnect(self) -> None:
        s = self._sock
        self._sock = None
        if s is not None:
            try:
                s.close()
            except OSError:
                pass
        with self._cond:
            self.pending.clear()
        self._acc.clear()
        if self._announced:
            LOG.info("Audio connection closed")
            self._announced = False

    def _peer_closed(self, s: socket.socket) -> bool:
        """The phone never sends audio-channel data: readable means EOF/reset."""
        try:
            readable, _, _ = select.select([s], [], [], 0)
            if not readable:
                return False
            return not s.recv(64)
        except (OSError, ValueError):
            return True

    def _sender_run(self) -> None:
        while not self.stop_event.is_set():
            s = self._sock
            if s is None:
                self._try_connect()
                continue

            frame = None
            with self._cond:
                if not self.pending:
                    self._cond.wait(0.1)
                if self.pending:
                    frame = self.pending.popleft()

            if frame is None:
                if self._peer_closed(s):
                    self._disconnect()
                    self.stop_event.wait(0.3)
                continue

            try:
                s.sendall(frame)
            except OSError:
                self._disconnect()
                self.stop_event.wait(0.3)
                continue
            self.frames_sent += 1
            if not self._announced:
                self._announced = True
                LOG.info("Audio streaming to iPhone")

    def _enqueue(self, frame: bytes) -> None:
        with self._cond:
            if len(self.pending) >= self.FLUSH_AT:
                self.pending.clear()
                self.flushes += 1
            self.pending.append(frame)
            self._cond.notify()

    # -- capture side ----------------------------------------------------
    def _find_loopback(self, pa, pyaudio):
        wasapi = pa.get_host_api_info_by_type(pyaudio.paWASAPI)
        default_out = pa.get_device_info_by_index(wasapi["defaultOutputDevice"])
        wanted = self.device_name.lower() if self.device_name else None
        for lb in pa.get_loopback_device_info_generator():
            if wanted:
                if wanted in lb["name"].lower():
                    return lb
            elif default_out["name"] in lb["name"]:
                return lb
        raise RuntimeError("No matching WASAPI loopback device (use --list-audio)")

    def _capture_run(self) -> None:
        try:
            import pyaudiowpatch as pyaudio
        except ImportError:
            LOG.error("PyAudioWPatch not installed - audio streaming disabled")
            return

        pa = pyaudio.PyAudio()
        stream = None
        try:
            device = self._find_loopback(pa, pyaudio)
            rate = int(device["defaultSampleRate"])
            ch = int(device["maxInputChannels"])
            LOG.info("Audio loopback: %s | %d Hz | %d ch", device["name"], rate, ch)
            resampler = LinearResampler(rate, AUDIO_RATE, 2) if rate != AUDIO_RATE else None

            def callback(in_data, frame_count, time_info, status):
                try:
                    self._on_audio(in_data, ch, resampler)
                except Exception as exc:  # never raise inside the PortAudio callback
                    LOG.debug("audio callback error: %s", exc)
                return (None, pyaudio.paContinue)

            stream = pa.open(
                format=pyaudio.paInt16,
                channels=ch,
                rate=rate,
                input=True,
                input_device_index=device["index"],
                frames_per_buffer=max(64, int(rate * 0.005)),
                stream_callback=callback,
            )
            while not self.stop_event.wait(0.2):
                pass
        except Exception as exc:
            LOG.error("Audio capture failed: %s", exc)
        finally:
            if stream is not None:
                try:
                    stream.stop_stream()
                    stream.close()
                except Exception:
                    pass
            pa.terminate()

    def _on_audio(self, in_data: bytes, ch: int, resampler: Optional[LinearResampler]) -> None:
        if not self.enabled or self._sock is None:
            self._acc.clear()
            return
        x = np.frombuffer(in_data, dtype=np.int16).astype(np.float32).reshape(-1, ch)
        stereo = to_stereo(x, ch)
        if resampler is not None:
            stereo = resampler.process(stereo)
        if stereo.size == 0:
            return
        self._acc += np.clip(stereo, -32768, 32767).astype("<i2").tobytes()
        while len(self._acc) >= PCM_BYTES:
            payload = bytes(self._acc[:PCM_BYTES])
            del self._acc[:PCM_BYTES]
            header = AUDIO_HEADER.pack(MAGIC_AUDIO, AUDIO_FORMAT_48K_STEREO_S16, self.seq)
            self.seq = (self.seq + 1) & 0xFFFF
            self._enqueue(header + payload)


def list_audio() -> None:
    try:
        import pyaudiowpatch as pyaudio
    except ImportError:
        print("PyAudioWPatch not installed")
        return
    pa = pyaudio.PyAudio()
    try:
        print("WASAPI loopback devices:")
        for lb in pa.get_loopback_device_info_generator():
            print(f"  [{lb['index']}] {lb['name']}  ({int(lb['defaultSampleRate'])} Hz, {lb['maxInputChannels']} ch)")
    finally:
        pa.terminate()


# --------------------------------------------------------------------------
# USB tunnels: pymobiledevice3 usbmux forward (hidden console window)
# --------------------------------------------------------------------------
class PortForwarder:
    """Keeps `python -m pymobiledevice3 usbmux forward PORT PORT` alive."""

    def __init__(self, port: int, extra_args: Optional[List[str]] = None) -> None:
        self.port = port
        self.extra_args = extra_args or []
        self.stop_event = threading.Event()
        self.proc: Optional[subprocess.Popen] = None
        self._restarting = False
        self.thread = threading.Thread(target=self._run, name=f"forward-{port}", daemon=True)

    def command(self) -> List[str]:
        return [
            sys.executable, "-m", "pymobiledevice3", "usbmux", "forward",
            *self.extra_args, str(self.port), str(self.port),
        ]

    def start(self) -> None:
        self.thread.start()

    def stop(self) -> None:
        self.stop_event.set()
        self._terminate()

    def restart(self) -> None:
        """Kill the tunnel; the supervisor loop starts a fresh one."""
        self._restarting = True
        self._terminate()

    def _terminate(self) -> None:
        proc = self.proc
        if proc is not None and proc.poll() is None:
            try:
                proc.terminate()
                proc.wait(timeout=2.0)
            except Exception:
                try:
                    proc.kill()
                except Exception:
                    pass

    def _run(self) -> None:
        creationflags = getattr(subprocess, "CREATE_NO_WINDOW", 0)  # no CMD window on Windows
        last_msg = ""
        last_time = 0.0
        while not self.stop_event.is_set():
            try:
                self.proc = subprocess.Popen(
                    self.command(),
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT,
                    text=True,
                    creationflags=creationflags,
                )
            except OSError as exc:
                LOG.error("Cannot start USB tunnel on port %d: %s", self.port, exc)
                self.stop_event.wait(2.0)
                continue

            LOG.debug("USB tunnel :%d started (pid %s)", self.port, self.proc.pid)
            tail: "collections.deque[str]" = collections.deque(maxlen=5)
            try:
                assert self.proc.stdout is not None
                for line in self.proc.stdout:
                    line = line.strip()
                    if line:
                        tail.append(line)
                        LOG.debug("[tunnel %d] %s", self.port, line)
            except (OSError, ValueError):
                pass
            rc = self.proc.wait()

            if self.stop_event.is_set():
                break
            if self._restarting:
                self._restarting = False
                LOG.debug("USB tunnel :%d restarted", self.port)
            else:
                msg = tail[-1] if tail else f"exit code {rc}"
                now = time.monotonic()
                if msg != last_msg or now - last_time > 15.0:
                    LOG.warning(
                        "USB tunnel :%d stopped (%s) - retrying. Cable connected? "
                        "iTunes / Apple Devices installed? iPhone trusted?",
                        self.port, msg,
                    )
                    last_msg, last_time = msg, now
            self.stop_event.wait(1.0)


# --------------------------------------------------------------------------
# TCP control client (PC connects to the iPhone's listener through the tunnel)
# --------------------------------------------------------------------------
class TcpControlClient:
    def __init__(
        self,
        backend: PadBackend,
        host: str,
        port: int,
        audio: Optional[TcpAudioStreamer],
        timeout_s: float = 0.5,
        stats: bool = False,
        on_stuck: Optional[Callable[[], None]] = None,
    ) -> None:
        self.backend = backend
        self.host = host
        self.port = port
        self.audio = audio
        self.timeout_s = timeout_s
        self.on_stuck = on_stuck

        self.stop_event = threading.Event()
        self.sock: Optional[socket.socket] = None
        self.online = False
        self.last_rx = 0.0
        self._offline_since = time.monotonic()
        self._last_unstick = 0.0
        self._status_msg = ""

        self.n_rx = 0
        self.n_bad = 0
        self.n_apply = 0
        self.apply_time = 0.0
        self.max_gap = 0.0

        self.threads = [
            threading.Thread(target=self._run, name="control-rx", daemon=True),
            threading.Thread(target=self._watchdog, name="watchdog", daemon=True),
        ]
        if stats:
            self.threads.append(threading.Thread(target=self._stats, name="stats", daemon=True))
        self._stats_audio = audio

    def start(self) -> None:
        for t in self.threads:
            t.start()

    def stop(self) -> None:
        self.stop_event.set()
        s = self.sock
        if s is not None:
            try:
                s.close()
            except OSError:
                pass
        for t in self.threads:
            t.join(timeout=1.5)

    # -- status ----------------------------------------------------------
    def _status(self, msg: str) -> None:
        if msg != self._status_msg:
            self._status_msg = msg
            LOG.info(msg)

    def _touch(self, now: float) -> None:
        if not self.online:
            self.online = True
            self._status_msg = ""
            LOG.info("iPhone connected over USB")
        if self.last_rx:
            gap = now - self.last_rx
            if gap < 1.0 and gap > self.max_gap:
                self.max_gap = gap
        self.last_rx = now

    def _go_offline(self) -> None:
        if self.online:
            self.online = False
            self._offline_since = time.monotonic()
            LOG.warning("iPhone disconnected - releasing all inputs")
            self.backend.neutral()
        self._status("Waiting for iPhone: connect the USB cable and open the PSController app")

    def _maybe_unstick(self) -> None:
        now = time.monotonic()
        if (
            self.on_stuck is not None
            and not self.online
            and now - self._offline_since > UNSTICK_AFTER_S
            and now - self._last_unstick > UNSTICK_AFTER_S
        ):
            self._last_unstick = now
            LOG.debug("Phone unreachable for %.0f s - restarting USB tunnels", now - self._offline_since)
            try:
                self.on_stuck()
            except Exception as exc:
                LOG.debug("on_stuck failed: %s", exc)

    # -- connection loop -------------------------------------------------
    def _connect(self) -> Optional[socket.socket]:
        try:
            s = socket.create_connection((self.host, self.port), timeout=1.0)
        except OSError:
            self._status("Waiting for USB tunnel (pymobiledevice3 usbmux forward)...")
            return None
        try:
            s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            s.settimeout(0.2)
        except OSError:
            s.close()
            return None
        return s

    def _run(self) -> None:
        boost_thread()
        while not self.stop_event.is_set():
            s = self._connect()
            if s is not None:
                self.sock = s
                self._serve(s)
                self.sock = None
                try:
                    s.close()
                except OSError:
                    pass
            if self.stop_event.is_set():
                break
            self._go_offline()
            self._maybe_unstick()
            self.stop_event.wait(0.4)

    def _serve(self, s: socket.socket) -> None:
        buf = bytearray()
        last = time.monotonic()
        while not self.stop_event.is_set():
            try:
                chunk = s.recv(512)
            except socket.timeout:
                if time.monotonic() - last > 3.0:
                    return  # dead link: reconnect
                continue
            except OSError:
                return
            if not chunk:
                return  # EOF: tunnel closed or phone gone
            last = time.monotonic()
            buf += chunk

            t0 = time.perf_counter()
            now = time.monotonic()
            state: Optional[PadState] = None
            while len(buf) >= 2:
                if buf[0] != MAGIC_CONTROL:       # resynchronise on the magic byte
                    del buf[0]
                    self.n_bad += 1
                    continue
                mtype = buf[1]
                if mtype == MSG_INPUT:
                    size = INPUT_STRUCT.size
                elif mtype == MSG_CONTROL:
                    size = CONTROL_STRUCT.size
                else:
                    del buf[0]
                    self.n_bad += 1
                    continue
                if len(buf) < size:
                    break
                packet = bytes(buf[:size])
                del buf[:size]
                result = self._handle(packet, mtype, now)
                if result is not None:
                    state = result
            if state is not None:  # TCP may deliver several packets at once: only the newest state matters
                self.backend.apply(state)
                self.n_apply += 1
                self.apply_time += time.perf_counter() - t0

    def _handle(self, packet: bytes, mtype: int, now: float) -> Optional[PadState]:
        if mtype == MSG_CONTROL:
            _, _, audio_on, _ = CONTROL_STRUCT.unpack(packet)
            self._touch(now)
            if self.audio is not None:
                self.audio.set_enabled(bool(audio_on))
            return None

        (_, _, _seq, buttons, dpad, flags,
         lx, ly, rx, ry, l2, r2, checksum) = INPUT_STRUCT.unpack(packet)
        if (sum(packet[:18]) & 0xFFFF) != checksum:
            self.n_bad += 1
            return None
        self._touch(now)
        self.n_rx += 1
        if flags & FLAG_NEUTRAL:
            return PadState()
        return PadState(buttons, dpad, lx, ly, rx, ry, l2, r2)

    # -- helper threads --------------------------------------------------
    def _watchdog(self) -> None:
        while not self.stop_event.wait(0.05):
            if self.online and (time.monotonic() - self.last_rx) > self.timeout_s:
                self.online = False
                self._offline_since = time.monotonic()
                LOG.warning("No input for %.0f ms - releasing all inputs", self.timeout_s * 1000)
                self.backend.neutral()

    def _stats(self) -> None:
        interval = 5.0
        while not self.stop_event.wait(interval):
            rx, bad, applies = self.n_rx, self.n_bad, self.n_apply
            apply_time, max_gap = self.apply_time, self.max_gap
            self.n_rx = self.n_bad = self.n_apply = 0
            self.apply_time = 0.0
            self.max_gap = 0.0
            avg_ms = (apply_time / applies * 1000.0) if applies else 0.0
            extra = ""
            if self._stats_audio is not None:
                extra = f" | audio sent={self._stats_audio.frames_sent} flushes={self._stats_audio.flushes}"
            LOG.info(
                "rx=%.0f pkt/s | bad=%d | max_gap=%.1f ms | driver_write_avg=%.3f ms%s",
                rx / interval, bad, max_gap * 1000.0, avg_ms, extra,
            )


# --------------------------------------------------------------------------
# main
# --------------------------------------------------------------------------
def main() -> int:
    ap = argparse.ArgumentParser(description="PSController server (USB only)")
    ap.add_argument("--port", type=int, default=CONTROL_PORT, help="control port, same on PC and iPhone (default 5005)")
    ap.add_argument("--audio-port", type=int, default=AUDIO_PORT, help="audio port, same on PC and iPhone (default 5006)")
    ap.add_argument("--mode", choices=["ds4", "x360"], default="ds4", help="virtual pad type (default ds4)")
    ap.add_argument("--no-forward", action="store_true", help="do not start pymobiledevice3 tunnels (you run them yourself)")
    ap.add_argument("--forward-args", default="", help="extra arguments for `usbmux forward`, e.g. a device selector")
    ap.add_argument("--no-audio", action="store_true", help="disable audio streaming")
    ap.add_argument("--audio-device", default=None, help="substring of the loopback device name")
    ap.add_argument("--list-audio", action="store_true", help="list WASAPI loopback devices and exit")
    ap.add_argument("--timeout", type=float, default=0.5, help="release inputs after N seconds of silence")
    ap.add_argument("--stats", action="store_true", help="print packet rate / jitter every 5 s")
    ap.add_argument("-v", "--verbose", action="store_true")
    args = ap.parse_args()

    logging.basicConfig(
        level=logging.DEBUG if args.verbose else logging.INFO,
        format="%(asctime)s %(levelname)-7s %(message)s",
        datefmt="%H:%M:%S",
    )

    if args.list_audio:
        list_audio()
        return 0

    boost_process()

    try:
        backend: PadBackend = DS4Backend() if args.mode == "ds4" else X360Backend()
    except Exception as exc:
        LOG.error("Cannot create the virtual gamepad: %s", exc)
        LOG.error("Make sure the ViGEmBus driver is installed and vgamepad is installed (pip install vgamepad).")
        return 1
    LOG.info("Virtual pad: %s", backend.name)

    forwarders: List[PortForwarder] = []
    if not args.no_forward:
        extra = shlex.split(args.forward_args)
        forwarders = [PortForwarder(args.port, extra)]
        if not args.no_audio:
            forwarders.append(PortForwarder(args.audio_port, extra))
        for f in forwarders:
            f.start()

    def restart_tunnels() -> None:
        for f in forwarders:
            f.restart()

    audio = None if args.no_audio else TcpAudioStreamer(LOCALHOST, args.audio_port, args.audio_device)
    client = TcpControlClient(
        backend, LOCALHOST, args.port, audio, args.timeout, args.stats,
        on_stuck=restart_tunnels if forwarders else None,
    )

    if audio is not None:
        audio.start()
    client.start()

    LOG.info("USB mode: connect the iPhone with a cable and open the PSController app")
    LOG.info("Press Ctrl+C to quit")

    try:
        while True:
            time.sleep(0.5)
    except KeyboardInterrupt:
        pass
    finally:
        client.stop()
        if audio is not None:
            audio.stop()
        for f in forwarders:
            f.stop()
        try:
            backend.neutral()
        except Exception:
            pass
        backend.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
