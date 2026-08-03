; stage1.asm - 512-byte boot sector
; Loads stage 2 from disk in track-aligned chunks for BIOS
; Fixes:
;  - saves the boot drive from DL
;  - retries INT 13h reads
;  - reads 17 sectors from track 0 / head 0, then 15 sectors from track 0 / head 1
;    so the CHS requests do not cross a floppy track boundary

; (C) 2026 - Svh03ra

; ________--------------======================== |  Changelog  | ==============--------------________
; Version 1.0 (28-Jul-26): Initial Release.
; Version 1.1 (03-Aug-26): Fixes compatibility to boot in LBA disk loading with a legacy CHS fallback.
; --------_____________========================= ||||||||||||||| =============_______________--------

[BITS 16]
[ORG 0x7C00]

STAGE2_LOAD_SEG equ 0x0800
STAGE2_SECTORS  equ 32

start:
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7C00
    sti
    cld

    mov [boot_drive], dl

    ; Check Enhanced Disk Drive support.
    mov bx, 0x55AA
    mov ah, 0x41
    mov dl, [boot_drive]
    int 0x13
    jc .legacy_chs
    cmp bx, 0xAA55
    jne .legacy_chs
    test cx, 1
    jz .legacy_chs

    ; Read LBA 1..32 into 0800:0000 with a Disk Address Packet.
    mov di, 3
.edd_retry:
    mov si, dap
    mov ah, 0x42
    mov dl, [boot_drive]
    int 0x13
    jnc .boot_stage2
    mov [last_status], ah
    call disk_reset
    dec di
    jnz .edd_retry

.legacy_chs:
    ; Physical floppy fallback: sectors 2..18 on head 0, then 1..15 on head 1.
    mov ax, STAGE2_LOAD_SEG
    mov es, ax
    xor bx, bx
    xor ch, ch
    mov cl, 2
    xor dh, dh
    mov al, 17
    call read_chs_retry
    jc disk_err

    mov bx, 17 * 512
    xor ch, ch
    mov cl, 1
    mov dh, 1
    mov al, 15
    call read_chs_retry
    jc disk_err

.boot_stage2:
    jmp STAGE2_LOAD_SEG:0x0000

; Input: ES:BX buffer, CH/CL/DH CHS, AL count. Output CF status.
read_chs_retry:
    mov si, 3
.retry:
    push ax
    mov ah, 0x02
    mov dl, [boot_drive]
    int 0x13
    jnc .chs_ok_pop
    mov [last_status], ah
    pop ax
    call disk_reset
    dec si
    jnz .retry
    stc
    ret
.chs_ok_pop:
    pop ax
    clc
    ret

disk_reset:
    push ax
    xor ah, ah
    mov dl, [boot_drive]
    int 0x13
    pop ax
    ret

disk_err:
    mov si, err
.print:
    lodsb
    test al, al
    jz .status
    mov ah, 0x0E
    xor bh, bh
    int 0x10
    jmp .print
.status:
    mov al, [last_status]
    mov ah, al
    shr al, 4
    call print_hex_nibble
    mov al, ah
    and al, 0x0F
    call print_hex_nibble
.hang:
    cli
    hlt
    jmp .hang

print_hex_nibble:
    and al, 0x0F
    add al, '0'
    cmp al, '9'
    jbe .out
    add al, 7
.out:
    mov ah, 0x0E
    xor bh, bh
    int 0x10
    ret

boot_drive:  db 0
last_status: db 1
err: db "Disk error ", 0

align 4
dap:
    db 0x10, 0
    dw STAGE2_SECTORS
    dw 0x0000, STAGE2_LOAD_SEG
    dq 1

times 510 - ($ - $$) db 0
dw 0xAA55
