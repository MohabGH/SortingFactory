"""Browser URL viewer launcher & AI MJPEG stream consumer for Sorting Factory.

In Automatic Mode, the mobile app hosts a live HTTP stream server directly on
the phone (e.g. `http://192.168.1.45:8080`).

  * To view the live video stream: open `http://<phone-ip>:8080` in any browser
    (this script opens the browser URL for you automatically unless
    `--no-browser` is passed, with no OpenCV desktop GUI window).
  * For AI classification: this script connects to `http://<phone-ip>:8080/stream`,
    parses incoming MJPEG frames with zero-lag latest-frame buffering, and
    passes each decoded frame to `classify_frame(frame)`.
"""

from __future__ import annotations

import argparse
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import webbrowser

import cv2
import numpy as np


def normalize_urls(raw_url: str) -> tuple[str, str]:
    """Returns `(browser_url, mjpeg_stream_url)` from a phone host or URL."""
    cleaned = raw_url.strip()
    if "://" not in cleaned:
        cleaned = f"http://{cleaned}"
    parsed = urllib.parse.urlsplit(cleaned)
    netloc = parsed.netloc or parsed.path
    scheme = parsed.scheme or "http"
    if ":" not in netloc:
        netloc = f"{netloc}:8080"

    base_url = urllib.parse.urlunsplit((scheme, netloc, "/", "", "")).rstrip("/")
    stream_url = urllib.parse.urlunsplit((scheme, netloc, "/stream", "", ""))
    return base_url, stream_url


def classify_frame(frame: cv2.typing.MatLike) -> str | None:
    """Hook for your AI object classifier (e.g. YOLO / PyTorch / MobileNet).

    Return a classification string (such as 'Red -> Bin 1') to log in terminal,
    or None when no prediction is active yet.
    """
    _ = frame
    return None


class LatestFrameMailbox:
    """Single-slot mailbox keeping only the freshest JPEG frame from `/stream`."""

    def __init__(self) -> None:
        self._cond = threading.Condition()
        self._latest: bytes | None = None
        self._closed = False
        self.frames_received = 0

    def push(self, jpeg_bytes: bytes) -> None:
        with self._cond:
            if self._closed:
                return
            self._latest = jpeg_bytes
            self.frames_received += 1
            self._cond.notify()

    def take_latest(self, timeout: float = 0.05) -> bytes | None:
        with self._cond:
            if self._latest is None and not self._closed:
                self._cond.wait(timeout=timeout)
            payload = self._latest
            self._latest = None
            return payload

    @property
    def is_closed(self) -> bool:
        return self._closed

    def close(self) -> None:
        with self._cond:
            self._closed = True
            self._cond.notify_all()


def read_mjpeg_stream(
    stream_url: str,
    mailbox: LatestFrameMailbox,
    *,
    timeout: float = 10.0,
) -> None:
    """Reads `multipart/x-mixed-replace` JPEG frames directly over HTTP."""
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    buffer = bytearray()

    while not mailbox.is_closed:
        try:
            with opener.open(stream_url, timeout=timeout) as resp:
                print(f"[Connected] Reading MJPEG stream from {stream_url}")
                buffer.clear()
                while not mailbox.is_closed:
                    chunk = resp.read(16384)
                    if not chunk:
                        break
                    buffer.extend(chunk)
                    _extract_jpegs(buffer, mailbox)
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            if mailbox.is_closed:
                break
            print(f"[Waiting] Cannot reach {stream_url} ({exc}); retrying in 1.5s...")
            time.sleep(1.5)


def _extract_jpegs(buffer: bytearray, mailbox: LatestFrameMailbox) -> None:
    """Extracts complete SOI..EOI JPEG frames from the rolling HTTP byte buffer."""
    while True:
        soi = buffer.find(b"\xff\xd8")
        if soi == -1:
            if len(buffer) > 2:
                del buffer[:-2]
            return
        if soi > 0:
            del buffer[:soi]

        eoi = buffer.find(b"\xff\xd9", 2)
        if eoi == -1:
            return

        frame_bytes = bytes(buffer[: eoi + 2])
        del buffer[: eoi + 2]
        mailbox.push(frame_bytes)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=(
            "Open the Automatic Mode live camera stream in a browser by URL "
            "and run AI classification on the MJPEG stream (no OpenCV UI window)."
        ),
    )
    parser.add_argument(
        "url",
        nargs="?",
        default="http://192.168.1.100:8080",
        help="Browser URL or IP shown on the phone in Automatic Mode",
    )
    parser.add_argument(
        "--no-browser",
        action="store_true",
        help="Do not automatically open the URL in the web browser",
    )
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    browser_url, stream_url = normalize_urls(args.url)

    print("Sorting Factory · Browser Stream & AI Consumer")
    print(f"  Browser Viewer URL : {browser_url}")
    print(f"  MJPEG AI Stream    : {stream_url}")
    print("  (Video is viewed in your browser — no OpenCV desktop UI window.)\n")

    if not args.no_browser:
        webbrowser.open(browser_url)

    mailbox = LatestFrameMailbox()
    reader_thread = threading.Thread(
        target=read_mjpeg_stream,
        args=(stream_url, mailbox),
        name="MjpegHttpReader",
        daemon=True,
    )
    reader_thread.start()

    processed = 0
    window_count = 0
    window_start = time.monotonic()

    try:
        while not mailbox.is_closed:
            jpeg = mailbox.take_latest(timeout=0.1)
            if jpeg is None:
                continue
            arr = np.frombuffer(jpeg, dtype=np.uint8)
            frame = cv2.imdecode(arr, cv2.IMREAD_COLOR)
            if frame is None:
                continue

            processed += 1
            window_count += 1
            prediction = classify_frame(frame)

            now = time.monotonic()
            elapsed = now - window_start
            if elapsed >= 2.0:
                fps = window_count / elapsed
                h, w = frame.shape[:2]
                pred_text = f" | AI: {prediction}" if prediction else ""
                print(f"[AI Stream] {w}x{h} @ {fps:.1f} FPS (#{processed}){pred_text}")
                window_count = 0
                window_start = now
    except KeyboardInterrupt:
        print("\nStopped AI stream consumer.")
    finally:
        mailbox.close()
        reader_thread.join(timeout=2.0)


if __name__ == "__main__":
    main()
