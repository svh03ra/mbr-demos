@echo off
REM Launch the bouncing-ball OS in QEMU
REM Press any key inside QEMU to reboot, close QEMU window to stop.

set QEMU=C:\msys64\mingw64\bin\qemu-system-i386.exe
set IMG=%~dp0os.img

"%QEMU%" -drive format=raw,file="%IMG%" -m 32 -rtc base=localtime