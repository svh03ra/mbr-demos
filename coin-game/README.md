# Coin Runner Game (MBR)

A bootable MBR (Master Boot Record) coin-collection game written in x86 Assembly (NASM), targeting 16-bit real mode on BIOS.

## Features

- **5 Levels of them**: with awesome-ness randomly generated seeds.
- **Legacy VGA**: using a 16-color palette out of a total of 256 colors _(320×200)_.
- **Sound Effects**: are built-in, including SFX like coin sounds and they use the real PC speaker.
- **Powerup Built-in**: it includes one powerup to make escaping easier, just press the spacebar.

## Controls

| Key | Action |
|-----|--------|
| ↑ ↓ ← → | Move player (Arrow Keys) |
| Space | Activate Powerup (Mini-Squeeze) |

## Requirements

- **NASM** (Netwide Assembler) 2.15+
- **Python 3** (for build script)
- It should be run any ancient real machines or VM.

## Build

```bash
git clone https://github.com/svh03ra/mbr-demos.git && cd coin-game
python tools/build.py
```

Or:
```
build.ps1
```

Output: `build/coin-game.img` (1.44 MB floppy image) ready to boot.

## Project Structure

```
coin-game/
├── src/
│   ├── boot.asm      # 512-byte MBR boot sector
│   ├── game.asm      # 16 KB game (stage 2)
│   └── sprites.inc   # Auto-generated sprite data
├── spr/
│   ├── player.png
│   ├── skull.png
│   ├── brick.png
│   ├── coin.png .. coin4.png
│   ├── 1up.png
│   └── hud/ (lives.png, clock.png)
├── tools/
│   └── build.py      # PNG→ASM converter + assembler + image builder
└── build/            # Output artifacts (gitignored)
```

## Technical Details

- **Boot sector**: Text mode init → CPU/memory/disk detection → EDD/LBA or CHS fallback → loads 32 sectors (16 KB) to 0000:0600 → VGA mode 13h → jumps to game
- **Game binary**: Exactly 16384 bytes (32 sectors), org 0x0600
- **Timer**: 18.2 Hz BIOS tick (INT 1Ah)
- **Sound**: PC Speaker via PIT channel 2 (ports 0x42-0x43, gate 0x61)
- **RNG**: Linear congruential generator seeded from BIOS tick
- **Sprites**: Embedded at build-time from PNG (1-bit transparency → VGA palette index 255)