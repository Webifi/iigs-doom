#!/usr/bin/env python3
"""Exercise the assembled IIgs code and HD image with the ref816 test machine."""
import argparse
import json
from pathlib import Path
import struct
import subprocess
import sys


# Number kept, period and the SHR origin for each view.
VIEWS = {10: (1, 1, 0, 0), 8: (3, 4, 20, 21), 7: (2, 3, 26, 28),
         5: (1, 2, 40, 42), 3: (1, 3, 53, 56), 2: (1, 4, 60, 63)}


def check_posts(path, sizes):
    """Compare visible SHR before the plane pass and before list replay."""
    frames = 0
    samples = {size: 0 for size in sizes}
    with path.open("rb") as trace:
        trace.readline()  # ref816 stream description
        start = None
        while line := trace.readline():
            header = json.loads(line)
            if "end" in header:
                break
            data = trace.read(header["bytes"])
            scene = data[:26880]
            tails = struct.unpack_from("<160H", data, 26880)
            if header["point"] == 0:
                start = scene, tails
                continue
            if start is None:
                continue
            old, first = start
            start = None
            records = data[27200:27200 + 65536]
            actual = data[27200 + 65536:-2]
            size = data[-2]  # VW_CUR, low byte
            keep, period, x0, y0 = VIEWS[size]
            covered = set()
            expected = bytearray(3520)
            frames += 1
            for x, (p, end) in enumerate(zip(first, tails)):
                visited = set()
                while p != end:
                    assert p not in visited, ("list cycle", frames, x, p)
                    visited.add(p)
                    kind, y = records[p:p+2]
                    if kind == 12:  # K_NEXT
                        p = y << 8
                        continue
                    if kind in (0, 6):  # K_TEX or K_TEXC
                        for row in range(y, records[p+2]):
                            if x % period < keep and row % period < keep:
                                col = x0 + x // period * keep + x % period
                                line = y0 + row // period * keep + row % period
                                i = line * 160 + col
                                assert scene[i] == old[i], ("covered SHR changed", size, frames, x, row)
                                covered.add(i)
                            offset = (row // 16) * 320 + x * 2 + (row % 16) // 8
                            expected[offset] |= 1 << (row % 8)
                    p += {0: 11, 2: 5, 6: 7, 8: 4, 10: 4}[kind]
            # Compare every bit, including transparent holes and newly exposed rows.
            assert actual == expected, ("wrong plane mask", frames)
            samples[size] += len(covered)
    assert frames >= 20 and all(samples.values()), (frames, samples)
    print(f"{frames} frames, {sum(samples.values())} covered SHR bytes, no plane overwrites")
    return samples


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ref816", type=Path, help="ref816 executable")
    parser.add_argument("make_image", type=Path, help="ref816's make_image.py")
    args = parser.parse_args()
    out = Path("build/plane-test")
    out.mkdir(parents=True, exist_ok=True)
    names = ("bmHundredths _Dp MM_BV planeOn I_Error pagedrawn _g_usergame "
             "_g_gamestate _g_gametic _g_gameaction _g_gamemap COLW "
             "R_PlanePrepare R_DrawLists MM_RECBASE MM_PLANE_MASK MM_PLANE_ROWS "
             "MM_PLANE_OPEN MM_PLANE_DP KBASE kernel kernelEnd MA").split()
    addresses = subprocess.check_output([sys.executable, "tools/symaddr.py",
                                         "build/doom.elf", *names], text=True)
    sym = dict(zip(names, (int(x, 16) for x in addresses.splitlines())))
    # The private page must fit between the row arrays and the disk buffers.
    assert 0x6000 <= sym["MM_PLANE_MASK"] <= sym["MM_PLANE_ROWS"] - 3520
    assert sym["MM_PLANE_ROWS"] + 6 * 336 <= sym["MM_PLANE_OPEN"]
    assert sym["MM_PLANE_OPEN"] + 336 <= sym["MM_PLANE_DP"] <= 0x7700
    assert sym["MM_PLANE_DP"] % 256 == 0
    copied = (sym["kernelEnd"] - sym["kernel"] + 1) & ~1
    assert sym["KBASE"] + copied <= (sym["MA"] & 255)
    size = sym["MM_BV"] + 0xb800
    khz = size + 0x34  # VW_BKHZ, viewwin.inc

    def prepare(name, disk, banks=128):
        dest = out / name
        subprocess.run([sys.executable, "-B", args.make_image, "--image", disk,
                        "--out", dest, "--banks", str(banks)], check=True)
        return dest

    def run(machine, *options):
        return json.loads(subprocess.check_output([args.ref816, "--stop-on-fault",
                                                  *options, machine / "memory.img"]))

    off = prepare("off", "build/doom-hd.po")
    for value in (0, 2800, 12500, 65530, 65531, 65534, 65535, 65536, 100000,
                  200000, 655355, 1000000):
        data = out / "khz.bin"
        data.write_bytes(value.to_bytes(4, "little"))
        result = run(off, "--reg", f"d={sym['_Dp'] & 0xff00:x}", "--reg", "s=3fff",
                     "--reg", "p=04", "--reg", "e=0", "--reg", "dbr=2",
                     "--call", f"{sym['bmHundredths']:06x}", "--load", f"{khz:x}:{data}")
        cpu = result["cpu"]
        assert result["end"]["reason"] == "return", result["end"]
        assert (cpu["x"] << 16 | cpu["a"]) == (value + 5) // 10, (value, cpu)
    print("MHz rounding and carry passed")

    def key(code):
        return f"+24 key {code} down\n+9 key {code} up\n"

    def play(machine, events, enabled, *extra):
        script = out / "events.txt"
        script.write_text(f"0 wait {sym['pagedrawn']:#x} 2 eq 1 2000\n" + events + "+1 stop\n")
        result = run(machine, "--cpu-hz", "12000000", "--frames", "18000",
                     "--disk", machine / "disk.hdv", "--input", script,
                     "--stop-pc", f"{sym['I_Error']:06x}", "--shot-dir", machine,
                     "--peek", f"{sym['planeOn']:06x}:2", *extra)
        assert result["end"]["reason"] == "stop", result["end"]
        assert not result["firmware"]["errors"], result["firmware"]
        # The unmodified v1.5 startup executes five BRKs. Map loads add none.
        assert result["opcodes"]["brk"] <= 5, result["opcodes"]
        assert result["peek"][f"{sym['planeOn']:06X}"] == ("0100" if enabled else "0000")

    # Esc, Options, Display & Sound, Floors & Ceilings, back, Save Settings.
    menu = (53, 61, 36, 61, 36, 61, 61, 61, 61, 36, 51, 61, 61, 61, 36)
    saved = out / "saved.hdv"
    play(off, "".join(map(key, menu)) + "+60 shot saved\n", True, "--disk-out", saved)
    on = prepare("on", saved)
    small = prepare("small", saved, 64)
    start = (key(53) + key(36) + key(36) +
             f"+0 wait {sym['_g_usergame']:#x} 2 eq 1 800\n"
             f"+0 wait {sym['_g_gamestate']:#x} 2 eq 0 600\n"
             f"+0 wait {sym['_g_gametic']:#x} 4 gain 2 800\n")

    def check_play(events, sizes, filename):
        trace = out / filename
        screen = f"e12000:26880+{sym['COLW']:06x}:320"
        records = f"{sym['MM_RECBASE']:06x}:65536+{sym['MM_PLANE_MASK']:06x}:3520+{size + 2:06x}:2"
        play(on, events, True,
             "--dump-at", f"pc={sym['R_PlanePrepare']:06x},ranges={screen}",
             "--dump-at", f"pc={sym['R_DrawLists']:06x},ranges={screen}+{records}",
             "--dump-stream", trace)
        return check_posts(trace, sizes)

    sizes = tuple(VIEWS)
    views = start + "+150 shot size10\n"
    for n in sizes[1:]:
        views += key(27) + f"+0 wait {size:#x} 2 eq {n} 260\n+180 shot size{n}\n"
    play(off, views, False)
    check_play(views, sizes, "views.trace")
    for n in sizes:
        a, b = [(folder / f"size{n}.shr").read_bytes() for folder in (off, on)]
        # Both halves of the E1M1 view must change, even at quarter size.
        for y in (0, 84):
            changes = sum(a[i] != b[i] for i in range(y * 160, (y + 84) * 160))
            assert changes > 80, (n, y, changes)
    print("Saved setting and six view sizes passed")

    # Run the opening of DEMO3 through Options > Benchmark. A final
    # screenshot alone misses the flicker between plane drawing and replay.
    benchmark = "".join(map(key, (53, 61, 36, 61, 61, 61, 36)))
    benchmark += f"+0 wait {size + 0x2c:#x} 2 eq 0xb3c7 400\n+1030 shot demo\n"
    demo = check_play(benchmark, (10,), "posts.trace")
    assert demo[10] > 10000, demo

    # Request ga_loadlevel, then wait for play to resume after each load.
    maps = start + "+150 shot map1\n"
    for n in range(2, 10):
        maps += (f"+2 poke {sym['_g_gamemap']:#x} 2 {n}\n"
                 f"+0 poke {sym['_g_gameaction']:#x} 2 1\n"
                 f"+0 wait {sym['_g_gameaction']:#x} 2 eq 0 1800\n"
                 f"+0 wait {sym['_g_gametic']:#x} 4 gain 4 1800\n+125 shot map{n}\n")
    for machine in (small, on):
        play(machine, maps, True)
        shots = {(machine / f"map{n}.shr").read_bytes()[:168 * 160] for n in range(1, 10)}
        assert len(shots) == 9, machine
    print("All nine map starts passed on 4 MB and 8 MB")


if __name__ == "__main__":
    main()
