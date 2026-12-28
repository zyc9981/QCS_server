"""Local TCSPC acquisition. Only the GUI thread touches Tk and Matplotlib."""
from fractions import Fraction
import threading
import time

import numpy as np


class FoldedHistogram:
    capacity = 2_000_000

    def __init__(self, frequency, ppm, block_s, bins):
        try:
            hz = Fraction(frequency) * (1 + Fraction(ppm) / 1_000_000)
            self.block_ps = round(Fraction(block_s) * 10**12)
            self.bins = int(bins)
        except (ValueError, ZeroDivisionError) as exc:
            raise ValueError("Enter numeric frequency, ppm, block duration and integer bins.") from exc
        if hz <= 0 or Fraction(frequency) <= 0 or hz > 10**12:
            raise ValueError("Effective repetition frequency must be positive and at most 1 THz.")
        if not 1 <= self.block_ps <= 2**63 - 1:
            raise ValueError("Block duration must be at least 1 ps and fit in a timestamp.")
        if not 1 <= self.bins <= 1_000_000:
            raise ValueError("Enter 1 to 1,000,000 histogram bins.")
        self.period = Fraction(10**12, 1) / hz
        self.period_ns = float(self.period / 1000)
        self.centers_ns = (np.arange(self.bins) + 0.5) * (self.period_ns / self.bins)
        self.origin = None
        self.block = 0
        self.counts = np.zeros(self.bins, dtype=np.int64)
        self.latest = None
        self.preview = None
        self.next_preview = 0
        self.error = None
        self.stop_event = threading.Event()

    def _accumulate(self, tags):
        if not tags.size:
            return
        # Keep the phase relative to the same origin even when rebasing a batch.
        num, den = self.period.numerator, self.period.denominator
        anchor = int(tags[0])
        phase = ((anchor - self.origin) * den) % num
        delta = tags - anchor
        limit = np.iinfo(np.int64).max
        if max(num, den, int(delta[-1]) * den + phase) <= limit:
            ticks = (delta * den + phase) % num
            if num * self.bins <= limit:
                indices = ticks * self.bins // num
            else:
                indices = (ticks * (self.bins / num)).astype(np.int64)
        else:
            # Very fine fractional ppm values can overflow int64 multiplication.
            period = float(self.period)
            folded = (delta + float(Fraction(phase, den))) % period
            indices = (folded * (self.bins / period)).astype(np.int64)
        self.counts += np.bincount(indices.clip(0, self.bins - 1), minlength=self.bins)

    def _consume(self, data):
        tags = np.asarray(data.getTimestamps(), dtype=np.int64)
        if data.hasOverflows or len(tags) >= self.capacity or np.any(np.asarray(data.getEventTypes()) != 0):
            raise RuntimeError("Time Tagger overflow or lost events. Restart TCSPC.")
        if self.origin is None:
            if not tags.size:
                return
            # The first SDK buffer may be empty before the stream clock starts.
            self.origin = int(tags[0])
        # Only the newest complete block is displayed. Retain the incomplete tail.
        watermark = int(data.tGetData)
        if tags.size:
            watermark = max(watermark, int(tags[-1]))
        elif watermark <= 0:
            return
        current = (watermark - self.origin) // self.block_ps
        if current < self.block:
            raise RuntimeError("Time Tagger clock moved backwards. Restart TCSPC.")
        if current > self.block:
            end = self.origin + current * self.block_ps
            stop = tags.searchsorted(end)
            start = 0
            if current > self.block + 1:
                self.counts.fill(0)
                start = tags.searchsorted(end - self.block_ps)
            self._accumulate(tags[start:stop])
            self.latest = (current, self.counts)
            self.preview = None
            self.counts = np.zeros(self.bins, dtype=np.int64)
            self.block = current
            tags = tags[stop:]
        self._accumulate(tags)
        if not self.block and time.monotonic() >= self.next_preview:
            self.preview = (watermark - self.origin, self.counts.copy())
            self.next_preview = time.monotonic() + 0.1

    def start(self, stream):
        self.thread = threading.Thread(target=self._run, args=(stream,), daemon=True)
        try:
            self.thread.start()
        except Exception:
            stream.stop()
            raise

    def _run(self, stream):
        try:
            while not self.stop_event.wait(0.005):
                self._consume(stream.getData())
        except Exception as exc:
            self.error = f"{type(exc).__name__}: {exc}"
            print(f"TCSPC acquisition stopped: {self.error}", flush=True)
        finally:
            try:
                stream.stop()
            except Exception as exc:
                self.error = self.error or str(exc)

    def stop(self):
        self.stop_event.set()
        self.thread.join()
