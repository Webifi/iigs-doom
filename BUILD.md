# Building

## You need

- macOS or Linux with GNU make and Python 3.9 or newer (standard library only).
- The Calypsi 65816 assembler and linker (version 5.18). By default the build
  looks in `tools/calypsi/bin`; otherwise pass them:
  `make AS=/path/to/as65816 LD=/path/to/ln65816`.
- `data/DOOM1.WAD` (the shareware WAD) and `data/music/*.mus` (the song data),
  both included.

## Build

```sh
make
```

This builds the game and writes the disk images to `build/`:

- `disk1.po` to `disk4.po`: the 800 KB 3.5-inch floppy set
- `doom-hd.po`: one bootable ProDOS hard disk volume
- `doom-scsi.hda`: the same volume with an Apple partition map, for SCSI

For an emulator that expects an HDV, copy `build/doom-hd.po` to `build/doom-hd.hdv`.
The two files have the same format. This build includes the new sector textures
and starts with them off. To start with them on, enable Floors & Ceilings and
choose Save Settings on a writable copy of the volume.

The music comes from `data/music`. The build needs no SoundFont. `make clean`
removes the build output.

## IIgs regression checks

After building, run the following with the ref816 test machine and its
`make_image.py` loader helper.

```sh
python3 tools/test_planes.py /path/to/ref816 /path/to/make_image.py
```

The test calls the assembled MHz conversion at the 16-bit boundary, saves the
menu option on a copy of the disk, compares both modes at all six view sizes
and loads E1M1 through E1M9 with 4 MB and 8 MB. It checks the bank 0
scratch layout and compares the sprite mask with every opaque post in
all six views and the opening of DEMO3. It checks that the plane pass
leaves those screen bytes untouched. It writes screenshots under
`build/plane-test/`. It starts at the game's entry point and uses scripted
map changes. It does not test a full playthrough or physical hardware.

## Options

- `make TIMEDEMO=1` starts the demo3 timedemo instead of the title screen
  (`TIMEDEMO=demo1` or `demo2` plays those demos).
- `make run` boots `build/disk1.po` with `mame` from your PATH and the Apple IIgs
  ROMs in `roms/` (the ROMs are not included).

## Your own music

To replace the songs, `tools/music` converts them from a General MIDI SoundFont.
See `tools/music/README.md`.

## Other WADs

The build works only with the shareware `DOOM1.WAD`. Another IWAD or a PWAD
will not work without real rework:

- The level tools read the maps by the names E1M1 to E1M9 and expect episode
  1's sky and the shareware textures, sprites and monsters. Episodes 2 to 4
  and Doom II maps are not handled.
- Much of the speed comes from tuning to these nine maps: the cache placement
  profile (`tools/levelhot.txt`), the memory window of 4 MB machines, and the
  grouping of maps and songs on the floppies (which are full).
- The 12 songs are converted one by one for the stock songs, and the demo2
  recording and the intermission map spots belong to these maps.

A PWAD that only replaces E1M1 to E1M9 might go through the build, but it is
not tested, may not fit in memory or on the disks, and would run slower.
