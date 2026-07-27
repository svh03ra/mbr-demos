@echo off
REM Build the 2-stage bouncing-ball OS into os.img
REM   stage1 = 512-byte MBR (boot sector)
REM   stage2 = OS body (loaded at 0x0800:0x0000, PIT-reprogrammed, FPS overlay)
REM Combined image layout:
REM   sector 1 = stage1.bin
REM   sectors 2..  = stage2.bin (32 sectors = 16 KB)

set NASM=C:\msys64\mingw64\bin\nasm.exe
set ROOT=%~dp0

echo [1/3] Assembling stage1 (MBR)...
"%NASM%" -f bin "%ROOT%stage1.asm" -o "%ROOT%stage1.bin"
if errorlevel 1 goto :err

echo [2/3] Assembling stage2 (OS body)...
"%NASM%" -f bin "%ROOT%stage2.asm" -o "%ROOT%stage2.bin"
if errorlevel 1 goto :err

echo [3/3] Combining image (stage1 + stage2)...
REM stage2.bin already padded to 32 sectors (16384 bytes) via `times 32*512`
copy /b "%ROOT%stage1.bin"+"%ROOT%stage2.bin" "%ROOT%os.img" >nul
if errorlevel 1 goto :err

echo [3.5/3] Padding to 1.44MB floppy...
REM 1.44MB = 1,474,560 bytes = 2880 sectors * 512
powershell -Command "$f='%ROOT%os.img'; $s=(Get-Item $f).Length; $t=1474560; if($s -lt $t){ $fs=[System.IO.FileStream]::new($f,[System.IO.FileMode]::Open,[System.IO.FileAccess]::Write); $fs.Seek(0,[System.IO.SeekOrigin]::End); $zero=[byte[]]::new($t-$s); $fs.Write($zero,0,$zero.Length); $fs.Close() }"
if errorlevel 1 goto :err

echo Done. Image: %ROOT%os.img
dir "%ROOT%os.img" | findstr /i "os.img"
exit /b 0

:err
echo BUILD FAILED.
exit /b 1