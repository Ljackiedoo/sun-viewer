"""
Tiny line-based protocol so Godot can follow the pipeline's progress.

Godot reads stdout line by line and only reacts to lines that start with
``@@``; everything else is shown as a plain log line.
"""
import sys


def progress(fraction: float, message: str) -> None:
    print(f"@@PROGRESS {fraction:.3f} {message}", flush=True)


def done(snapshot_dir) -> None:
    print(f"@@DONE {snapshot_dir}", flush=True)


def error(message: str) -> None:
    print(f"@@ERROR {message}", flush=True)


def log(message: str) -> None:
    print(message, flush=True)


class Stage:
    """Maps the progress of one stage onto a sub-range [lo, hi] of the total."""

    def __init__(self, lo: float, hi: float):
        self.lo, self.hi = lo, hi

    def __call__(self, fraction: float, message: str) -> None:
        progress(self.lo + (self.hi - self.lo) * min(max(fraction, 0.0), 1.0), message)

    def sub(self, lo: float, hi: float) -> "Stage":
        span = self.hi - self.lo
        return Stage(self.lo + span * lo, self.lo + span * hi)


def warn(message: str) -> None:
    print(f"WARNING: {message}", file=sys.stdout, flush=True)
