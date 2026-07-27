# Bouncing Ball Demo

A 16-bit real-mode MBR Demo written in x86 assembly (NASM) that boots from a 1.44MB floppy image and renders an animated multi-ball physics simulation on VGA text mode with PS/2 mouse support.

![Screenshot](screenshot.png)

## Features

- **Animated physics** — balls bounce off walls, ceiling, and floor with gravity, damping, and velocity-based stop detection
- **Multi-ball spawn** — press **Space** to spawn up to 50 balls at random positions with random colors and velocities
- **PS/2 mouse** — move the cursor to grab and fling balls (swipe-drag with velocity inheritance)
- **60 FPS rendering** — PIT reprogrammed to 60 Hz with vsync (VGA retrace wait) to prevent tearing
- **CPU speed detection** — real-time MHz/GHz display using RDTSC + CPUID, with cycles-per-frame (CPF) counter
- **Debug overlay** — toggle with **Tab** to see ball state, gravity, mouse coordinates, and keyboard hints

## Controls

| Key | Action |
|-----|--------|
| **Space** | Spawn a new ball |
| **Enter** | Toggle pause (physics on/off) |
| **Ctrl+Enter** | Toggle auto-bounce mode (forever bounce) |
| **Tab** | Toggle debug overlay |
| **ESC** | Reset to initial state |
| **Mouse drag** | Click and drag balls, release to fling |

## Building

### Prerequisites

- [NASM](https://www.nasm.us/) (Netwide Assembler)
- PowerShell (for padding the image to 1.44MB)

### Build

```bat
rebuild.bat
```

This assembles `stage1.asm` → `stage1.bin` (512-byte MBR) and `stage2.asm` → `stage2.bin` (16KB OS body), concatenates them into `os.img`, and pads to 1,474,560 bytes (1.44MB floppy).

### Run

```bat
run.bat
```

Launches the image in QEMU (`qemu-system-i386`). Also works in VirtualBox, 86Box, or real hardware via floppy/USB boot.

## Architecture

### Boot Flow

```
BIOS loads stage1 (sector 0) → 0x7C00
  ├─ Saves boot drive from DL
  ├─ Reads 17 sectors (track 0, head 0) into 0x0800:0x0000
  └─ Reads 15 sectors (track 0, head 1) into 0x0800:0x2200
      └─ Jumps to stage2 entry point

stage2 (0x0800:0x0000)
  ├─ Sets VGA 80x25 text mode, hides cursor
  ├─ Reprograms PIT channel 0 to 60 Hz
  ├─ Installs custom IRQ0 handler
  ├─ Initializes PS/2 mouse (defaults → sample rate 100Hz → enable data reporting)
  ├─ Calibrates CPU speed via RDTSC (checks CPUID support first)
  ├─ Clears boot residue from VGA memory
  └─ Enters main_loop (60 Hz tick-driven)
```

### Memory Layout

| Segment | Address | Contents |
|---------|---------|----------|
| `0x0000` | `0x7C00` | Stage1 (MBR), then scratch |
| `0x0800` | `0x0000` | Stage2 code + data (16KB) |
| `0xB800` | VGA text | 80×25 character + attribute pairs |

### Ball Data Structure

Each ball is stored as a 14-byte record (`BALL_STRIDE = 14`):

| Offset | Size | Field |
|--------|------|-------|
| +0 | 2 | X position (8.8 fixed-point) |
| +2 | 2 | Y position (8.8 fixed-point) |
| +4 | 2 | VX velocity (8.8 fixed-point) |
| +6 | 2 | VY velocity (8.8 fixed-point) |
| +8 | 2 | Previous integer X (for erase) |
| +10 | 2 | Previous integer Y (for erase) |
| +12 | 1 | VGA color attribute (0x01–0x0F) |
| +13 | 1 | Grounded flag (1 = at rest on floor) |

### Physics

- **Fixed-point math**: 8.8 format (256 = 1.0 screen unit)
- **Gravity**: 0x0004 per tick (~0.016 units/tick²)
- **Damping**: 75% on floor/ceiling bounce (0x00C0 / 256)
- **Ground stop**: balls below velocity threshold (0x0018) settle to rest
- **Speed kick**: horizontal velocity below minimum (0x0018) gets reset to initial speed

### Display

- **FPS counter** — top-left, white-on-black (`0x70`), updates once per second
- **Ball counter** — top-right, white-on-black
- **CPU info** — row 1, white-on-red (`0x4F`), shows speed (MHz/GHz), cycles/frame (CPF), and scanlines/sec (SPC)
- **Debug panel** — rows 22–24, white-on-red, shows ball state, gravity, mouse coords, keyboard help
- **Per-object erase** — old ball/cursor positions cleared before redraw (no full-screen clear per frame = no tearing)

## File Structure

```
Current : --
├── stage1.asm       # 512-byte MBR bootloader
├── stage2.asm       # OS body (~1700 lines, ~16KB)
├── os.img           # Bootable 1.44MB floppy image (Compiled)
├── rebuild.bat      # Build script (NASM + padding)
├── run.bat          # QEMU launch script
```
