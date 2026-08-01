"""Build the 16-colour MBR Coin Game disk image from its supplied PNG sprites."""
from __future__ import annotations

import struct
import subprocess
import sys
import zlib
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "src"
BUILD = ROOT / "build"
SPRITES = ROOT / "spr"

VGA16 = [
    (0, 0, 0), (0, 0, 170), (0, 170, 0), (0, 170, 170),
    (170, 0, 0), (170, 0, 170), (170, 85, 0), (170, 170, 170),
    (85, 85, 85), (85, 85, 255), (85, 255, 85), (85, 255, 255),
    (255, 85, 85), (255, 85, 255), (255, 255, 85), (255, 255, 255),
]


def png_rgba(path: Path) -> tuple[int, int, list[tuple[int, int, int, int]]]:
    """Read the project's small, non-interlaced palette/RGBA PNGs dependency-free."""
    raw = path.read_bytes()
    if raw[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"{path} is not a PNG")
    chunks: dict[bytes, list[bytes]] = {}
    offset = 8
    while offset < len(raw):
        length = struct.unpack_from(">I", raw, offset)[0]
        kind = raw[offset + 4:offset + 8]
        chunks.setdefault(kind, []).append(raw[offset + 8:offset + 8 + length])
        offset += length + 12
    width, height, depth, colour_type, compression, filtering, interlace = struct.unpack(
        ">IIBBBBB", chunks[b"IHDR"][0]
    )
    if compression or filtering or interlace or depth not in (4, 8) or colour_type not in (3, 6):
        raise ValueError(f"unsupported PNG encoding in {path}")
    bpp = 4 if colour_type == 6 else 1
    stride = (width * depth + 7) // 8 if colour_type == 3 else width * 4
    compressed = zlib.decompress(b"".join(chunks[b"IDAT"]))
    rows: list[bytes] = []
    previous = bytearray(stride)
    offset = 0
    for _ in range(height):
        filter_kind = compressed[offset]
        offset += 1
        row = bytearray(compressed[offset:offset + stride])
        offset += stride
        for index, value in enumerate(row):
            left = row[index - bpp] if index >= bpp else 0
            up = previous[index]
            upper_left = previous[index - bpp] if index >= bpp else 0
            if filter_kind == 1:
                row[index] = (value + left) & 255
            elif filter_kind == 2:
                row[index] = (value + up) & 255
            elif filter_kind == 3:
                row[index] = (value + ((left + up) >> 1)) & 255
            elif filter_kind == 4:
                predictor = left + up - upper_left
                pa, pb, pc = abs(predictor - left), abs(predictor - up), abs(predictor - upper_left)
                closest = left if pa <= pb and pa <= pc else up if pb <= pc else upper_left
                row[index] = (value + closest) & 255
            elif filter_kind != 0:
                raise ValueError(f"unsupported PNG row filter {filter_kind} in {path}")
        rows.append(bytes(row))
        previous = row
    if colour_type == 6:
        return width, height, [tuple(row[index:index + 4]) for row in rows for index in range(0, stride, 4)]
    palette = chunks[b"PLTE"][0]
    transparency = chunks.get(b"tRNS", [b""])[0]
    pixels: list[tuple[int, int, int, int]] = []
    for row in rows:
        indexes: list[int] = []
        for value in row:
            indexes.extend((value >> 4, value & 15) if depth == 4 else (value,))
        for palette_index in indexes[:width]:
            red, green, blue = palette[palette_index * 3:palette_index * 3 + 3]
            alpha = transparency[palette_index] if palette_index < len(transparency) else 255
            pixels.append((red, green, blue, alpha))
    return width, height, pixels


def vga_index(pixel: tuple[int, int, int, int]) -> int:
    red, green, blue, alpha = pixel
    if alpha < 128:
        return 255  # The real-mode blitter's transparent value.
    return min(range(16), key=lambda item: sum((a - b) ** 2 for a, b in zip((red, green, blue), VGA16[item])))


def asm_sprite(label: str, path: Path, flipped: bool = False) -> str:
    width, height, pixels = png_rgba(path)
    colours = [vga_index(pixel) for pixel in pixels]
    if flipped:
        colours = [colour for y in range(height) for colour in reversed(colours[y * width:(y + 1) * width])]
    lines = [f"{label}: db {width}, {height}"]
    for start in range(0, len(colours), 16):
        lines.append("    db " + ", ".join(f"0x{value:02X}" for value in colours[start:start + 16]))
    return "\n".join(lines)


def write_sprites() -> None:
    assets = [
        ("sprite_player", SPRITES / "player.png", True),
        ("sprite_skull", SPRITES / "skull.png", False),
        ("sprite_brick", SPRITES / "brick.png", False),
        ("sprite_coin1", SPRITES / "coin.png", True),
        ("sprite_coin2", SPRITES / "coin2.png", True),
        ("sprite_coin3", SPRITES / "coin3.png", True),
        ("sprite_coin4", SPRITES / "coin4.png", False),
        ("sprite_1up", SPRITES / "1up.png", False),
        ("sprite_lives", SPRITES / "hud" / "lives.png", False),
        ("sprite_clock", SPRITES / "hud" / "clock.png", False),
    ]
    output = ["; Generated by tools/build.py - do not hand edit."]
    for label, path, needs_flip in assets:
        output.append(asm_sprite(label, path))
        if needs_flip:
            output.append(asm_sprite(label + "_flip", path, flipped=True))
    (SRC / "sprites.inc").write_text("\n\n".join(output) + "\n", encoding="ascii")


def run(command: list[str]) -> None:
    print("+", " ".join(command))
    subprocess.run(command, cwd=ROOT, check=True)


def main() -> int:
    BUILD.mkdir(exist_ok=True)
    write_sprites()
    run(["nasm", "-f", "bin", "src/boot.asm", "-o", "build/boot.bin"])
    run(["nasm", "-f", "bin", "src/game.asm", "-o", "build/game.bin"])
    boot = (BUILD / "boot.bin").read_bytes()
    game = (BUILD / "game.bin").read_bytes()
    if len(boot) != 512 or len(game) != 32 * 512:
        raise RuntimeError("unexpected boot/game sector size")
    image = bytearray(1_474_560)  # 1.44 MiB floppy for reliable CHS BIOS reads.
    image[:512] = boot
    image[512:512 + len(game)] = game
    output = BUILD / "coin-game.img"
    output.write_bytes(image)
    print(f"Built {output} (boot 512 B, game {len(game)} B)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
