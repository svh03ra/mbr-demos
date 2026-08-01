$ErrorActionPreference = 'Stop'
& .\build.ps1
& qemu-system-i386 -drive if=floppy,format=raw,file=build/coin-game.img -boot a -m 16M
