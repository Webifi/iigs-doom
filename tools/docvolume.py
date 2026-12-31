"""Volume registers of the Ensoniq DOC in an Apple IIgs.

An IIgs plays a low volume register much quieter than a linear scale does.
Register 64 is 16 dB below 255, not 12, and register 32 is 30 dB below it, not
18. Its volume amplifier drives the DOC's volume reference through a diode with
1 kOhm to ground, so each level loses the voltage drop of that diode.
Recordings of three machines follow this curve.
"""
import math

FULL_SCALE = 5.0                        # volts at the amplifier for register 256
SATURATION, EMISSION = 5.2e-9, 1.9      # the diode: amperes, factor
THERMAL, LOAD = 0.025852, 1000.0        # volts, ohms


def _reference(reg):
    """Volts at the DOC's volume reference."""
    volts = FULL_SCALE * reg / 256
    low, high = 0.0, volts / LOAD       # the current
    for _ in range(64):
        mid = (low + high) / 2
        if mid * LOAD + EMISSION * THERMAL * math.log1p(mid / SATURATION) > volts:
            high = mid
        else:
            low = mid
    return low * LOAD


# What each register sounds like: 1.0 for 255.
LEVEL = [_reference(reg) / _reference(255) for reg in range(256)]


def register_for(level):
    """The register nearest in decibels to level (above 0, 1.0 for 255)."""
    return min(range(1, 256), key=lambda reg: abs(math.log(LEVEL[reg] / level)))
