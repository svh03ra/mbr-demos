; BIOS/CSM boot sector. Loads the 16 KiB game safely below the VGA aperture.
[bits 16]
[org 0x7C00]

%define GAME_LOAD 0x0600

start:
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7C00
    cld
    mov [boot_drive], dl
    sti

    mov ax, 0x0003
    int 0x10
    mov si, debug_message
    call print_string

    ; Hard-disk/USB BIOS boot numbers normally support EDD/LBA. Real floppy
    ; drives use the standard 18-sector, two-head CHS layout below.
    mov dl, [boot_drive]
    test dl, 0x80
    jz .floppy
    call read_edd
    jnc .loaded
.floppy:
    call read_floppy
    jc disk_error
.loaded:
    mov si, ready_message
    call print_string
    call wait_for_debug
    jmp 0x0000:GAME_LOAD

disk_error:
    mov si, error_message
    call print_string
.hang:
    cli
    hlt
    jmp .hang

; Read LBAs 1..32 with INT 13h extensions to 0000:0600.
read_edd:
    mov bx, 0x55AA
    mov ah, 0x41
    mov dl, [boot_drive]
    int 0x13
    jc .fail
    cmp bx, 0xAA55
    jne .fail
    test cx, 1
    jz .fail
    mov byte [retries], 3
.retry:
    mov si, dap
    mov ah, 0x42
    mov dl, [boot_drive]
    int 0x13
    jnc .ok
    xor ax, ax
    mov dl, [boot_drive]
    int 0x13
    dec byte [retries]
    jnz .retry
.fail:
    stc
    ret
.ok:
    clc
    ret

; Standard 1.44 MiB floppy: sectors 2..18 on head 0, then 1..15 on head 1.
read_floppy:
    xor ax, ax
    mov es, ax
    mov bx, GAME_LOAD
    mov al, 17
    mov cl, 2
    xor dh, dh
    call read_chs
    jc .done
    mov bx, GAME_LOAD + 17*512
    mov al, 15
    mov cl, 1
    mov dh, 1
    call read_chs
.done:
    ret

; AL=count, CL=sector, DH=head, ES:BX=destination, cylinder 0.
read_chs:
    mov [read_count], al
    mov [read_sector], cl
    mov [read_head], dh
    mov byte [retries], 3
.retry:
    mov ah, 0x02
    mov al, [read_count]
    xor ch, ch
    mov cl, [read_sector]
    mov dh, [read_head]
    mov dl, [boot_drive]
    int 0x13
    jnc .ok
    xor ax, ax
    mov dl, [boot_drive]
    int 0x13
    dec byte [retries]
    jnz .retry
    stc
    ret
.ok:
    clc
    ret


; Leave the useful boot report visible for about 1.5 seconds.
wait_for_debug:
    push ax
    push bx
    mov ah, 0
    int 0x1A
    mov bx, dx
.wait:
    mov ah, 0
    int 0x1A
    sub dx, bx
    cmp dx, 27
    jb .wait
    pop bx
    pop ax
    ret

print_string:
    lodsb
    test al, al
    jz .done
    mov ah, 0x0E
    xor bh, bh
    mov bl, 0x0B
    int 0x10
    jmp print_string
.done:
    ret

boot_drive  db 0
read_count  db 0
read_sector db 0
read_head   db 0
retries     db 0

align 4
dap:
    db 0x10, 0
    dw 32
    dw GAME_LOAD, 0
    dq 1

debug_message db 13,10,'***** STARTING PROGRAM *****',13,10
              db 'CPU: 16-bit real mode',13,10
              db 'Disk: BIOS/CSM read',13,10
              db 'Stage 2: loading 16 KiB',13,10
              db 'Sprites: All set ready.',13,10
              db 'Input: IRQ1 held-key arrows',13,10,0
ready_message db 'Load OK - starting VGA mode 13h...',13,10,0
error_message db 'DISK ERROR: stage 2 load failed.',13,10,0

times 510-($-$$) db 0
dw 0xAA55
