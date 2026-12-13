#!/usr/bin/env python3
"""uart-stamp.py <port> <logfile> [duration_s] — timestamped UART capture.

Closes the EXP-G stage-1 caveat (2026-12-12 23:5x): the plain capture had no
per-line arrival timestamps, so a BL30 'exit_reason' line could not be placed
at ms-vs-60s after suspend entry. This tool prefixes EVERY line with the host
wall clock (ms resolution) as it arrives, unbuffered, so the log is trustworthy
while still running (the block-buffering trap that caused a 'console silent'
misdiagnosis cannot happen here — writes are flushed per line).

Usage (run as a TRACKED background process BEFORE the freeze):
    python3 -u scripts/uart-stamp.py /dev/ttyUSB0 ~/exp-g-uart.log 900
Then note the host time of the suspend command; the delta to the first
resumed-side BL30/kernel line is the wake latency.

One process per serial port, always (skill rule). Raw os.read — no pyserial
dependency; set the line discipline first:
    stty -F /dev/ttyUSB0 115200 raw -echo -hupcl
"""
import os
import sys
import time
import errno

def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    port, logfile = sys.argv[1], sys.argv[2]
    duration = float(sys.argv[3]) if len(sys.argv) > 3 else 0.0

    # O_NONBLOCK so the deadline check fires even with no data arriving
    fd = os.open(port, os.O_RDONLY | os.O_NOCTTY | os.O_NONBLOCK)
    deadline = (time.time() + duration) if duration > 0 else None
    buf = b""
    t0 = time.time()
    with open(logfile, "ab", buffering=0) as out:
        out.write(
            f"\n==== stamp-start {time.strftime('%Y-%m-%dT%H:%M:%S')} "
            f"epoch={t0:.3f} port={port} ====\n".encode()
        )
        while True:
            if deadline and time.time() > deadline:
                break
            try:
                chunk = os.read(fd, 4096)
            except OSError as e:
                if e.errno == errno.EAGAIN:
                    time.sleep(0.01)
                    continue
                raise
            if not chunk:
                time.sleep(0.005)
                continue
            buf += chunk
            while b"\n" in buf:
                line, buf = buf.split(b"\n", 1)
                ts = time.time()
                stamp = time.strftime("%H:%M:%S", time.localtime(ts))
                out.write(
                    f"[{stamp}.{int((ts % 1) * 1000):03d} +{ts - t0:8.3f}] ".encode()
                    + line.rstrip(b"\r")
                    + b"\n"
                )
        if buf:
            ts = time.time()
            out.write(f"[partial] {buf!r}\n".encode())
        out.write(b"==== stamp-end ====\n")

if __name__ == "__main__":
    main()
