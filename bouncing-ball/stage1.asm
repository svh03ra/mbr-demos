; stage1.asm - 512-byte boot sector
; Loads stage 2 from disk in track-aligned chunks for BIOS
; Fixes:
;  - saves the boot drive from DL
;  - retries INT 13h reads
;  - reads 17 sectors from track 0 / head 0, then 15 sectors from track 0 / head 1
;    so the CHS requests do not cross a floppy track boundary

; (C) 2026 - Svh03ra

[BITS 16]
[ORG 0x7C00]

STAGE2_LOAD_SEG   equ 0x0800
STAGE2_LOAD_OFF   equ 0x0000
STAGE2_SECTORS    equ 32
FIRST_CHUNK       equ 17
SECOND_CHUNK      equ STAGE2_SECTORS - FIRST_CHUNK

start:
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7C00
    sti

    mov [boot_drive], dl


    xor ah, ah
    mov dl, [boot_drive]
    int 0x13

    ; First chunk: sector 2..18 (17 sectors), head 0, cylinder 0.
    mov dl, [boot_drive]
    mov ax, STAGE2_LOAD_SEG
    mov es, ax
    xor bx, bx
    xor ch, ch
    mov cl, 2
    xor dh, dh
    mov al, FIRST_CHUNK
    mov di, 3
.read_first:
    mov ah, 0x02
    int 0x13
    jnc .first_ok
    xor ah, ah
    mov dl, [boot_drive]
    int 0x13
    dec di
    jnz .read_first
    jmp disk_err
.first_ok:

    ; Second chunk: sector 1..15 (15 sectors), head 1, cylinder 0.
    mov dl, [boot_drive]
    mov ax, STAGE2_LOAD_SEG
    mov es, ax
    mov bx, FIRST_CHUNK * 512
    xor ch, ch
    mov cl, 1
    mov dh, 1
    mov al, SECOND_CHUNK
    mov di, 3
.read_second:
    mov ah, 0x02
    int 0x13
    jnc .stage2_ok
    xor ah, ah
    mov dl, [boot_drive]
    int 0x13
    dec di
    jnz .read_second
    jmp disk_err

.stage2_ok:
    jmp STAGE2_LOAD_SEG:STAGE2_LOAD_OFF

disk_err:
    mov si, err
.eprint:
    lodsb
    test al, al
    jz .hang
    mov ah, 0x0E
    xor bh, bh
    int 0x10
    jmp .eprint
.hang:
    hlt
    jmp .hang

boot_drive: db 0
err: db "Disk error!",13,10,0

times 510 - ($ - $$) db 0
dw 0xAA55