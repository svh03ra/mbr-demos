; stage2.asm - Multi-ball bouncing ball OS with text-mode screen
; (C) 2026 - Svh03ra

[BITS 16]
[ORG 0x0000]

; ---- Constants ----
WIDTH        equ 80
HEIGHT       equ 25
RATE_HZ      equ 60
VIDEO_SEG    equ 0xB800
IVT_SEG      equ 0x0000
MAX_BALLS    equ 50
BALL_STRIDE  equ 14

; 8.8 fixed-point physics (slower for easier clicking)
GRAVITY      equ 0x0004
INIT_VX      equ 0x0040
INIT_VY      equ -0x0050
MIN_VX       equ 0x0018
DAMP_FLOOR   equ 0x00C0
DAMP_CEIL    equ 0x00C0
GROUND_STOP_VY equ 0x0018

PIT_DIVISOR  equ 1193182 / RATE_HZ
MOUSE_RAW_SHIFT equ 7       ; 0.125 pixel per PS/2 count (slower, easier control)
MOUSE_SMOOTH_SHIFT equ 2    ; follow 1/4 of the remaining distance per frame
MOUSE_FLING_THRESHOLD equ 0x00A0 ; legacy threshold
MOUSE_FLING_BOOST_SHIFT equ 1    ; legacy boost
MOUSE_DRAG_VEL_LIMIT    equ 0x0180 ; lower cap so fast swipes stay only a bit fast
SWIPE_SLOW_LIMIT        equ 0x0040 ; slow swipe -> slow ball movement
SWIPE_NORMAL_LIMIT      equ 0x00A0 ; normal swipe -> unchanged
SWIPE_LITTLE_FAST_LIMIT equ 0x0100 ; a little bit fast -> slightly faster
SWIPE_BIT_FAST_LIMIT    equ 0x0180 ; a bit fast -> capped here

start:
    cli
    mov ax, 0x0800
    mov ds, ax
    mov ss, ax
    mov sp, 0x7C00

    push es
    xor ax, ax
    mov es, ax
    mov ah, 0x00
    mov al, 0x03
    int 0x10
    mov ah, 0x01
    mov ch, 0x20
    mov cl, 0x00
    int 0x10
    pop es

    ; Reprogram PIT
    mov al, 0x36
    out 0x43, al
    mov ax, PIT_DIVISOR
    out 0x40, al
    mov al, ah
    out 0x40, al

    ; Install IRQ0
    push es
    xor ax, ax
    mov es, ax
    mov ax, [es:0x08*4]
    mov [bios_irq0_off], ax
    mov ax, [es:0x08*4+2]
    mov [bios_irq0_seg], ax
    mov ax, irq0_handler
    mov [es:0x08*4], ax
    mov ax, cs
    mov [es:0x08*4+2], ax
    pop es

    call mouse_init

    ; Init first ball at center
    mov word [ball_count], 1
    call init_first_ball

    mov word [frame], 0
    mov word [fps_frames], 0
    mov word [fps_timer], 0
    mov word [ps_frames], 0
    mov word [mouse_x], 40 * 256
    mov word [mouse_y], 12 * 256
    mov word [mouse_target_x], 40 * 256
    mov word [mouse_target_y], 12 * 256
    mov word [mouse_last_target_x], 40 * 256
    mov word [mouse_last_target_y], 12 * 256
    mov word [mouse_drag_vx], 0
    mov word [mouse_drag_vy], 0
    mov byte [mouse_buttons], 0
    mov byte [mouse_dragging], 0
    mov byte [mouse_drag_idx], 0
    mov byte [mouse_pkt_state], 0
    mov word [old_mouse_x], 40
    mov word [old_mouse_y], 12
    mov word [rand_seed], 0xDEAD
    mov byte [ground_spawn_armed], 1

    sti

    ; One-time full screen clear (VGA text memory may have BIOS/bootloader residue)
    call clear_screen
    call speaker_off
    mov byte [sound_active], 0
    mov word [sound_off_tick], 0

main_loop:
    mov ax, [tick_counter]
.wait:
    hlt
    cmp ax, [tick_counter]
    je .wait

    ; Read TSC at frame start (if TSC available)
    cmp word [cpu_mhz], 0
    je .no_tsc_start
    rdtsc
    mov [tsc_frame_lo], ax
    mov [tsc_frame_hi], dx
.no_tsc_start:

    call mouse_poll
    call smooth_mouse
    call sound_update

    ; --- Check keyboard ---
    mov ah, 0x01
    int 0x16
    jz .no_key
    mov ah, 0x00
    int 0x16
    ; AL=ASCII, AH=scan code
    cmp al, ' '
    jne .k_check_enter
    call play_space_note
    call spawn_ball
    jmp .no_key
.k_check_enter:
    cmp ah, 0x1C                ; Enter scan code
    jne .k_check_tab
    cmp al, 0x0A                ; Ctrl+Enter produces AL=0x0A (linefeed)
    je .k_ctrl_enter
    ; Plain Enter: toggle pause
    xor byte [bounce_enabled], 1
    jmp .no_key
.k_ctrl_enter:
    ; Ctrl+Enter: toggle auto-bounce mode (forever bounce)
    xor byte [auto_bounce], 1
    ; when enabling auto-bounce, force physics on
    cmp byte [auto_bounce], 1
    jne .no_key
    mov byte [bounce_enabled], 1
    jmp .no_key
.k_check_tab:
    cmp al, 0x09                ; Tab
    jne .k_check_esc
    xor byte [debug_enabled], 1
    jmp .no_key
.k_check_esc:
    cmp al, 27                  ; ESC
    jne .no_key
    call reset_state
.no_key:

    ; --- Drag logic: check mouse button state ---
    mov al, [mouse_buttons]
    test al, 1
    jz .mouse_up

    ; Left button is DOWN (drag / swipe-fling mode)
    cmp byte [mouse_dragging], 1
    je .continue_drag

    ; Not dragging yet - find ball under cursor (Â±1 pixel hitbox)
    mov cx, [ball_count]
    test cx, cx
    jz .no_drag
    xor bx, bx                   ; ball index = 0
    mov si, balls_data
.find_ball:
    ; Check X: |mouse_x/256 - ball_x/256| <= 1
    mov ax, [mouse_x]
    shr ax, 8
    mov dx, [si]
    shr dx, 8
    sub ax, dx                   ; ax = mouse - ball
    jns .xfpos
    neg ax
.xfpos:
    cmp ax, 1
    ja .next_try
    ; Check Y: |mouse_y/256 - ball_y/256| <= 1
    mov ax, [mouse_y]
    shr ax, 8
    mov dx, [si+2]
    shr dx, 8
    sub ax, dx
    jns .yfpos
    neg ax
.yfpos:
    cmp ax, 1
    ja .next_try
    ; Found ball under cursor!
    mov byte [mouse_dragging], 1
    mov [mouse_drag_idx], bl
    mov word [mouse_drag_vx], 0
    mov word [mouse_drag_vy], 0
    mov ax, [mouse_target_x]
    mov [mouse_last_target_x], ax
    mov ax, [mouse_target_y]
    mov [mouse_last_target_y], ax
    jmp .continue_drag
.next_try:
    add si, BALL_STRIDE
    inc bx
    dec cx
    jnz .find_ball
    jmp .no_drag

.continue_drag:
    ; Move the dragged ball and keep a swipe velocity based on cursor delta
    movzx si, byte [mouse_drag_idx]
    mov ax, si
    mov dx, BALL_STRIDE
    mul dx
    add ax, balls_data
    mov si, ax

    ; Snap the ball to the visible cursor
    mov ax, [mouse_x]
    mov [si], ax
    mov ax, [mouse_y]
    mov [si+2], ax

    ; Compute a low-pass filtered swipe velocity from cursor movement
    mov ax, [mouse_target_x]
    sub ax, [mouse_last_target_x]
    mov bx, [mouse_drag_vx]
    sar bx, MOUSE_FLING_BOOST_SHIFT
    add ax, bx
    mov [mouse_drag_vx], ax
    mov ax, [mouse_target_x]
    mov [mouse_last_target_x], ax

    mov ax, [mouse_target_y]
    sub ax, [mouse_last_target_y]
    mov bx, [mouse_drag_vy]
    sar bx, MOUSE_FLING_BOOST_SHIFT
    add ax, bx
    mov [mouse_drag_vy], ax
    mov ax, [mouse_target_y]
    mov [mouse_last_target_y], ax

    ; Keep the dragged ball's physics state in sync until release
    mov ax, [mouse_drag_vx]
    cmp ax, MOUSE_DRAG_VEL_LIMIT
    jle .vx_ok_hi
    mov ax, MOUSE_DRAG_VEL_LIMIT
    jmp .vx_store
.vx_ok_hi:
    cmp ax, -MOUSE_DRAG_VEL_LIMIT
    jge .vx_store
    mov ax, -MOUSE_DRAG_VEL_LIMIT
.vx_store:
    mov [mouse_drag_vx], ax
    mov [si+4], ax

    mov ax, [mouse_drag_vy]
    cmp ax, MOUSE_DRAG_VEL_LIMIT
    jle .vy_ok_hi
    mov ax, MOUSE_DRAG_VEL_LIMIT
    jmp .vy_store
.vy_ok_hi:
    cmp ax, -MOUSE_DRAG_VEL_LIMIT
    jge .vy_store
    mov ax, -MOUSE_DRAG_VEL_LIMIT
.vy_store:
    mov [mouse_drag_vy], ax
    mov [si+6], ax
    jmp .physics_done

.mouse_up:
    cmp byte [mouse_dragging], 1
    jne .mouse_up_clear
    call apply_drag_fling
.mouse_up_clear:
    mov byte [mouse_dragging], 0
    mov word [mouse_drag_vx], 0
    mov word [mouse_drag_vy], 0
.no_drag:

    ; --- Update physics for all balls ---
    cmp byte [bounce_enabled], 0
    jz .physics_done
    cmp byte [auto_bounce], 1
    je .phys_run
.phys_run:
    mov cx, [ball_count]
    test cx, cx
    jz .physics_done
    mov si, balls_data
.phys_loop:
    push cx

    ; When auto-bounce is OFF, a grounded ball should stay at rest on the floor.
    cmp byte [auto_bounce], 1
    je .apply_gravity
    cmp byte [si+13], 1
    jne .apply_gravity
    mov ax, [si+2]
    cmp ax, (HEIGHT-1) * 256
    jb .clear_grounded
    mov word [si+2], (HEIGHT-1) * 256
    mov word [si+6], 0
    jmp .pnext_ball
.clear_grounded:
    mov byte [si+13], 0
.apply_gravity:
    ; gravity
    mov ax, [si+6]
    add ax, GRAVITY
    mov [si+6], ax

    ; update position
    mov ax, [si]
    add ax, [si+4]
    mov [si], ax
    mov ax, [si+2]
    add ax, [si+6]
    mov [si+2], ax

    ; floor
    mov ax, [si+2]
    cmp ax, (HEIGHT-1) * 256
    jl .ceil
    mov ax, (HEIGHT-1) * 256
    mov [si+2], ax
    mov ax, [si+6]
    neg ax
    call play_ground_note
    cmp byte [auto_bounce], 1
    je .store_floor_vy
    mov bx, ax
    sar bx, 2
    sub ax, bx
    mov bx, ax
    test bx, bx
    jns .abs_ok
    neg bx
.abs_ok:
    cmp bx, GROUND_STOP_VY
    jae .keep_bouncing
    xor ax, ax
    mov byte [si+13], 1
    jmp .store_floor_vy
.keep_bouncing:
    mov byte [si+13], 0
.store_floor_vy:
    mov [si+6], ax
    jmp .pwalls
.ceil:
    cmp ax, 0
    jge .pwalls
    xor ax, ax
    mov [si+2], ax
    mov ax, [si+6]
    neg ax
    mov bx, ax
    sar bx, 2
    sub ax, bx
    mov [si+6], ax
.pwalls:
    mov ax, [si]
    cmp ax, 0
    jge .pright
    xor ax, ax
    mov [si], ax
    neg word [si+4]
    jmp .pspeedkick
.pright:
    cmp ax, (WIDTH-1) * 256
    jl .pspeedkick
    mov ax, (WIDTH-1) * 256
    mov [si], ax
    neg word [si+4]
.pspeedkick:
    mov ax, [si+4]
    test ax, ax
    jns .pvabs
    neg ax
.pvabs:
    cmp ax, MIN_VX
    jae .pnext_ball
    mov ax, [si+4]
    test ax, ax
    js .pk_neg
    mov word [si+4], INIT_VX
    jmp .pnext_ball
.pk_neg:
    mov word [si+4], -INIT_VX
.pnext_ball:
    add si, BALL_STRIDE
    pop cx
    dec cx
    jnz .phys_loop
.physics_done:
    call check_ground_spawn

    ; --- Wait for vertical retrace to prevent tearing ---
    call wait_vsync

    ; --- Pre-draw: clear debug rows (row 1 + rows 22-24) when debug is OFF ---
    cmp byte [debug_enabled], 0
    jnz .pre_draw_done
    push es
    mov ax, VIDEO_SEG
    mov es, ax
    ; clear row 1
    mov di, 1 * WIDTH * 2
    mov cx, WIDTH
    mov ax, 0x0720
.clr_r1_pre:
    mov [es:di], ax
    add di, 2
    loop .clr_r1_pre
    ; clear rows 22, 23, 24
    mov di, 22 * WIDTH * 2
    mov cx, WIDTH * 3
.clr_dbg_pre:
    mov [es:di], ax
    add di, 2
    loop .clr_dbg_pre
    pop es
.pre_draw_done:

    ; --- Draw all balls ---
    push es
    mov ax, VIDEO_SEG
    mov es, ax

    mov cx, [ball_count]
    test cx, cx
    jz .draw_done
    mov si, balls_data
.draw_loop:
    push cx

    ; erase old position
    mov dx, [si+8]
    mov cx, [si+10]
    cmp dx, WIDTH
    jae .skip_erase
    cmp cx, HEIGHT
    jae .skip_erase
    imul bx, cx, WIDTH*2
    shl dx, 1
    add bx, dx
    mov word [es:bx], 0x0720
.skip_erase:

    ; compute new integer position
    mov ax, [si]
    shr ax, 8
    mov [si+8], ax
    mov dx, ax
    mov ax, [si+2]
    shr ax, 8
    mov [si+10], ax
    mov cx, ax

    cmp dx, WIDTH
    jb .dxok
    mov dx, WIDTH-1
.dxok:
    cmp cx, HEIGHT
    jb .dyok
    mov cx, HEIGHT-1
.dyok:

    ; draw ball with its stored color
    mov al, [si+12]
    mov ah, al
    imul bx, cx, WIDTH*2
    shl dx, 1
    add bx, dx
    mov al, 'O'
    mov [es:bx], ax

    add si, BALL_STRIDE
    pop cx
    dec cx
    jnz .draw_loop
.draw_done:

    ; --- Erase old cursor ---
    mov ax, [old_mouse_x]
    mov dx, ax
    mov ax, [old_mouse_y]
    mov cx, ax
    cmp dx, WIDTH
    jae .skip_cur_erase
    cmp cx, HEIGHT
    jae .skip_cur_erase
    imul bx, cx, WIDTH*2
    shl dx, 1
    add bx, dx
    mov word [es:bx], 0x0720
.skip_cur_erase:

    ; --- Draw new cursor ---
    mov ax, [mouse_x]
    shr ax, 8
    mov [old_mouse_x], ax
    mov dx, ax
    mov ax, [mouse_y]
    shr ax, 8
    mov [old_mouse_y], ax
    mov cx, ax
    cmp dx, WIDTH
    jb .cxok
    mov dx, WIDTH-1
.cxok:
    cmp cx, HEIGHT
    jb .cyok
    mov cx, HEIGHT-1
.cyok:
    imul bx, cx, WIDTH*2
    shl dx, 1
    add bx, dx
    mov word [es:bx], 0x0FDB

    pop es

    ; --- FPS bookkeeping ---
    inc word [fps_frames]
    inc word [ps_frames]
    mov ax, [tick_counter]
    sub ax, [fps_timer]
    cmp ax, RATE_HZ
    jb .fps_no_update
    mov ax, [fps_frames]
    cmp ax, 99
    jbe .okcap
    mov ax, 99
.okcap:
    mov [fps_display], ax
    mov ax, [tick_counter]
    mov [fps_timer], ax
    xor ax, ax
    mov [fps_frames], ax
.fps_no_update:

    ; --- Render FPS:XX.XX at top-left ---
    push es
    mov ax, VIDEO_SEG
    mov es, ax
    mov di, 0x0000

    mov si, fps_label
    mov cx, 5
    mov ah, 0x70
.fpspre:
    lodsb
    mov [es:di], ax
    add di, 2
    loop .fpspre

    mov ax, [fps_display]
    xor dx, dx
    mov cx, 10
    div cx
    mov bx, ax
    mov al, bl
    add al, '0'
    mov ah, 0x70
    mov [es:di], ax
    add di, 2
    mov al, dl
    add al, '0'
    mov ah, 0x70
    mov [es:di], ax
    add di, 2

    mov byte [es:di], '.'
    mov byte [es:di+1], 0x70
    add di, 2

    mov ax, [tick_counter]
    sub ax, [fps_timer]
    cmp ax, RATE_HZ
    jb .frac_ok
    mov ax, RATE_HZ-1
.frac_ok:
    mov cx, 100
    mul cx
    mov cx, RATE_HZ
    xor dx, dx
    div cx
    xor dx, dx
    mov cx, 10
    div cx
    push dx
    add al, '0'
    mov ah, 0x70
    mov [es:di], ax
    add di, 2
    pop ax
    add al, '0'
    mov ah, 0x70
    mov [es:di], ax

    ; --- Render "Balls: XX" top-right (row 0, right-aligned) ---
    mov di, (80 - 9) * 2        ; col 71, row 0
    mov si, balls_label
    mov cx, 7
    mov ah, 0x70
.ballpre:
    lodsb
    mov [es:di], ax
    add di, 2
    loop .ballpre

    mov ax, [ball_count]
    xor dx, dx
    mov cx, 10
    div cx
    push dx
    add al, '0'
    mov ah, 0x70
    mov [es:di], ax
    add di, 2
    pop ax
    add al, '0'
    mov ah, 0x70
    mov [es:di], ax

    pop es

    ; --- CPU + debug rows: only when debug enabled ---
    cmp byte [debug_enabled], 0
    jz .no_debug

    ; --- CPU info row 1 (white on red) ---
    push es
    mov ax, VIDEO_SEG
    mov es, ax

    mov di, 1 * WIDTH * 2

    ; "CPU:"
    mov ah, 0x4F
    mov si, cpu_label
    mov cx, 4
.cpunext:
    lodsb
    mov [es:di], ax
    add di, 2
    loop .cpunext

    ; CPU speed value
    cmp word [cpu_mhz], 0
    je .show_na
    mov ax, [cpu_mhz]
    cmp ax, 1000
    jae .show_ghz

    ; MHz: "XXX.XXMHz"
    mov ah, 0x4F
    mov ax, [cpu_mhz]
    call write_num_u16
    mov ah, 0x4F
    mov word [es:di], 0x4F00 + '.'
    add di, 2
    mov ax, [cpu_frac]
    cmp ax, 10
    jae .frac2
    mov word [es:di], 0x4F00 + '0'
    add di, 2
.frac2:
    call write_num_u16
    mov ah, 0x4F
    mov si, mhz_label
    mov cx, 4
.cpmhz:
    lodsb
    mov [es:di], ax
    add di, 2
    loop .cpmhz
    jmp .show_pipe1

.show_ghz:
    ; GHz: "X.XXGHz"
    ; NOTE: AX = cpu_mhz on entry, do NOT clobber before div
    xor dx, dx
    mov cx, 1000
    div cx
    push dx
    call write_num_u16
    mov ah, 0x4F
    mov word [es:di], 0x4F00 + '.'
    add di, 2
    pop ax
    xor dx, dx
    mov cx, 10
    div cx
    cmp ax, 10
    jae .ghz_frac_ok
    mov word [es:di], 0x4F00 + '0'
    add di, 2
.ghz_frac_ok:
    call write_num_u16
    mov ah, 0x4F
    mov si, ghz_label
    mov cx, 4
.cpgz:
    lodsb
    mov [es:di], ax
    add di, 2
    loop .cpgz
    jmp .show_pipe1

.show_na:
    mov word [es:di], 0x4F00 + 'N'
    mov word [es:di+2], 0x4F00 + '/'
    mov word [es:di+4], 0x4F00 + 'A'
    mov word [es:di+6], 0x4F00 + ' '
    mov word [es:di+8], 0x4F00 + ' '
    add di, 10

.show_pipe1:
    ; " | "
    mov word [es:di], 0x4F00 + ' '
    mov word [es:di+2], 0x4F00 + '|'
    mov word [es:di+4], 0x4F00 + ' '
    add di, 6

    ; "CPF:"
    mov ah, 0x4F
    mov si, cpf_label
    mov cx, 4
.cpf_next:
    lodsb
    mov [es:di], ax
    add di, 2
    loop .cpf_next
    ; cycles per frame (live)
    mov ah, 0x4F
    mov ax, [cpu_cpf]
    call write_num_u16

    ; " | "
    mov ah, 0x4F
    mov word [es:di], 0x4F00 + ' '
    mov word [es:di+2], 0x4F00 + '|'
    mov word [es:di+4], 0x4F00 + ' '
    add di, 6

    ; "SPC:"
    mov ah, 0x4F
    mov si, spc_label
    mov cx, 4
.spc_next:
    lodsb
    mov [es:di], ax
    add di, 2
    loop .spc_next
    ; scanlines/sec = 400 * 60 = 24000
    mov ah, 0x4F
    mov ax, 24000
    call write_num_u16

    pop es

    ; --- Debug panel: only when debug enabled ---
    cmp byte [debug_enabled], 0
    jz .no_debug
    push es
    mov ax, VIDEO_SEG
    mov es, ax

    ; Row 22: header line - erase full row
    mov di, 22 * WIDTH * 2
    mov cx, WIDTH
    mov ax, 0x4F20           ; space with red bg, white fg
.dbg_erase1:
    mov [es:di], ax
    add di, 2
    loop .dbg_erase1

    ; Row 22: "Bounce:X Auto:X Grav:XX"
    mov di, 22 * WIDTH * 2
    mov si, dbg_bounce_label
    mov cx, 7
    mov ah, 0x4F
.dbl1:
    lodsb
    mov [es:di], ax
    add di, 2
    loop .dbl1
    ; bounce state
    mov al, [bounce_enabled]
    add al, '0'
    mov ah, 0x4F
    mov [es:di], ax
    add di, 2
    ; " Auto:"
    mov si, dbg_auto_label
    mov cx, 6
.dbl2:
    lodsb
    mov [es:di], ax
    add di, 2
    loop .dbl2
    ; auto_bounce state
    mov al, [auto_bounce]
    add al, '0'
    mov ah, 0x4F
    mov [es:di], ax
    add di, 2
    ; " Grav:"
    mov si, dbg_grav_label
    mov cx, 6
.dbl3:
    lodsb
    mov [es:di], ax
    add di, 2
    loop .dbl3
    ; gravity value (hex byte)
    mov al, [grav_display]
    call write_hex_byte
    ; " Mouse:"
    mov si, dbg_mouse_label
    mov cx, 7
.dbl4:
    lodsb
    mov [es:di], ax
    add di, 2
    loop .dbl4
    ; mouse_x integer
    mov ax, [mouse_x]
    shr ax, 8
    call write_num_u16
    ; "/"
    mov word [es:di], 0x4F00 + '/'
    add di, 2
    ; mouse_y integer
    mov ax, [mouse_y]
    shr ax, 8
    call write_num_u16

    ; Row 23: ball details header - erase
    mov di, 23 * WIDTH * 2
    mov cx, WIDTH
    mov ax, 0x4F20
.dbg_erase2:
    mov [es:di], ax
    add di, 2
    loop .dbg_erase2

    ; Row 23: show up to 4 balls' info
    mov di, 23 * WIDTH * 2
    mov cx, [ball_count]
    test cx, cx
    jz .dbg_no_balls
    cmp cx, 4
    jbe .dbg_ball_ok
    mov cx, 4
.dbg_ball_ok:
    xor bx, bx              ; ball index
    mov si, balls_data
.dbg_ball_loop:
    push cx
    push si
    push bx
    ; "B"
    mov byte [es:di], 'B'
    mov byte [es:di+1], 0x4F
    add di, 2
    ; ball index
    pop ax
    push ax
    add al, '0'
    mov ah, 0x4F
    mov [es:di], ax
    add di, 2
    ; " x:"
    mov word [es:di], 0x4F00 + ':'
    mov byte [es:di+2], 'x'
    mov byte [es:di+3], 0x4F
    add di, 4
    pop bx
    pop si
    push si
    push bx
    ; x integer
    mov ax, [si]
    shr ax, 8
    call write_num_u16
    ; " y:"
    mov word [es:di], 0x4F00 + ':'
    mov byte [es:di+2], 'y'
    mov byte [es:di+3], 0x4F
    add di, 4
    pop bx
    pop si
    push si
    push bx
    ; y integer
    mov ax, [si+2]
    shr ax, 8
    call write_num_u16
    ; " vx:"
    mov word [es:di], 0x4F00 + ':'
    mov byte [es:di+2], 'v'
    mov byte [es:di+3], 'x'
    mov byte [es:di+4], 0x4F
    add di, 5
    pop bx
    pop si
    push si
    push bx
    ; vx signed
    mov ax, [si+4]
    call write_num_s16
    ; " vy:"
    mov word [es:di], 0x4F00 + ':'
    mov byte [es:di+2], 'v'
    mov byte [es:di+3], 'y'
    mov byte [es:di+4], 0x4F
    add di, 5
    pop bx
    pop si
    push si
    ; vy signed
    mov ax, [si+6]
    call write_num_s16
    ; " c:"
    mov word [es:di], 0x4F00 + ':'
    mov byte [es:di+2], 'c'
    mov byte [es:di+3], 0x4F
    add di, 4
    ; color as hex
    mov al, [si+12]
    call write_hex_byte
    ; space separator
    mov word [es:di], 0x4F00 + ' '
    add di, 2
    pop si
    add si, BALL_STRIDE
    pop cx
    dec cx
    jnz .dbg_ball_loop
.dbg_no_balls:

    ; Row 24: erase
    mov di, 24 * WIDTH * 2
    mov cx, WIDTH
    mov ax, 0x4F20
.dbg_erase3:
    mov [es:di], ax
    add di, 2
    loop .dbg_erase3
    ; Row 24: "ENTER=pause CTRL+ENT=auto TAB=debug ESC=reset SPACE=add"
    mov di, 24 * WIDTH * 2
    mov si, dbg_help_label
    mov cx, dbg_help_len
    mov ah, 0x4F
.dbg_help:
    lodsb
    mov [es:di], ax
    add di, 2
    loop .dbg_help

    pop es
.no_debug:

    ; Read TSC at frame end, compute cycles/frame
    cmp word [cpu_mhz], 0
    je .no_tsc_end
    rdtsc
    sub ax, [tsc_frame_lo]
    sbb dx, [tsc_frame_hi]
    mov [cpu_cpf], ax
.no_tsc_end:

    cmp byte [cpu_calibrated], 1
    je .cpu_cal_done
    call calibrate_cpu
    mov byte [cpu_calibrated], 1
.cpu_cal_done:
    jmp main_loop

; ---------------------------------------------------------
; reset_state - Reset all balls to initial state (no reboot)
; ---------------------------------------------------------
reset_state:
    push di
    push cx
    mov word [ball_count], 1
    call init_first_ball
    ; zero out remaining ball records
    mov cx, MAX_BALLS - 1
    mov di, balls_data + BALL_STRIDE
.rs_loop:
    push cx
    mov cx, BALL_STRIDE
    xor al, al
.rs_byte:
    mov [di], al
    inc di
    dec cx
    jnz .rs_byte
    pop cx
    dec cx
    jnz .rs_loop
    ; reset mouse drag state after ESC reset
    mov byte [mouse_dragging], 0
    mov byte [auto_bounce], 0
    ; reset mouse to center
    mov word [mouse_x], 40 * 256
    mov word [mouse_y], 12 * 256
    mov word [mouse_target_x], 40 * 256
    mov word [mouse_target_y], 12 * 256
    mov byte [ground_spawn_armed], 1
    call speaker_off
    mov byte [sound_active], 0
    mov word [sound_off_tick], 0
    call clear_screen
    pop cx
    pop di
    ret

; ---------------------------------------------------------
; clear_screen - Clear the entire 80x25 text screen
; ---------------------------------------------------------
clear_screen:
    push bx
    push cx
    push di
    push es
    mov ax, VIDEO_SEG
    mov es, ax
    xor di, di
    mov cx, WIDTH * HEIGHT
    mov ax, 0x0720
    rep stosw
    pop es
    pop di
    pop cx
    pop bx
    mov ax, VIDEO_SEG
    ret

; ---------------------------------------------------------
; init_first_ball
; ---------------------------------------------------------
init_first_ball:
    push di
    push ax
    mov di, balls_data
    mov word [di], 40 * 256
    mov word [di+2], 4 * 256
    mov word [di+4], INIT_VX
    mov word [di+6], INIT_VY
    mov word [di+8], 40
    mov word [di+10], 4
    call rand
    mov al, ah
    and al, 0x0F
    jnz .ifc_ok
    mov al, 0x0F
.ifc_ok:
    mov [di+12], al
    mov byte [di+13], 0
    pop ax
    pop di
    ret

; ---------------------------------------------------------
; spawn_ball - random position + random color from ALL visible colors (total: 15)
; ---------------------------------------------------------
spawn_ball:
    mov ax, [ball_count]
    cmp ax, MAX_BALLS
    jae .spawn_done

    ; calculate offset = ball_count * BALL_STRIDE
    mov bx, ax
    mov ax, BALL_STRIDE
    mul bx
    add ax, balls_data
    mov di, ax

    ; random X: middle area (col 15..64)
    call rand
    xor dx, dx
    mov cx, 50
    div cx
    add dx, 15
    shl dx, 8
    mov [di], dx

    ; random Y: middle area (row 3..14)
    call rand
    xor dx, dx
    mov cx, 12
    div cx
    add dx, 3
    shl dx, 8
    mov [di+2], dx

    ; random velocity X
    call rand
    mov al, ah          ; use high byte for better variation
    test al, 0x80
    jz .rvx_pos
    ; negative vx
    neg al
    and al, 0x7F
    or al, 0x20
    mov ah, 0xFF
    jmp .rvx_store
.rvx_pos:
    and al, 0x7F
    or al, 0x20
    xor ah, ah
.rvx_store:
    mov [di+4], ax

    ; random velocity Y (upward)
    call rand
    mov al, ah
    and al, 0x3F
    or al, 0x20
    neg al
    mov ah, 0xFF
    mov [di+6], ax

    ; old positions
    mov ax, [di]
    shr ax, 8
    mov [di+8], ax
    mov ax, [di+2]
    shr ax, 8
    mov [di+10], ax

    ; random color from ALL 15 visible VGA colors (0x01..0x0F)
    call rand
    mov al, ah          ; use high byte for better distribution
    and al, 0x0F
    jnz .color_ok
    mov al, 0x01        ; avoid black (0x00)
.color_ok:
    mov [di+12], al
    mov byte [di+13], 0

    inc word [ball_count]
.spawn_done:
    ret



; ---------------------------------------------------------
; spawn_top_ball - spawn a ball that enters from the top
; ---------------------------------------------------------
spawn_top_ball:
    mov ax, [ball_count]
    cmp ax, MAX_BALLS
    jae .spawn_done

    ; calculate offset = ball_count * BALL_STRIDE
    mov bx, ax
    mov ax, BALL_STRIDE
    mul bx
    add ax, balls_data
    mov di, ax

    ; random X: middle area (col 15..64)
    call rand
    xor dx, dx
    mov cx, 50
    div cx
    add dx, 15
    shl dx, 8
    mov [di], dx

    ; spawn right at the top
    mov word [di+2], 0 * 256

    ; random velocity X
    call rand
    mov al, ah
    test al, 0x80
    jz .rvx_pos
    neg al
    and al, 0x7F
    or al, 0x20
    mov ah, 0xFF
    jmp .rvx_store
.rvx_pos:
    and al, 0x7F
    or al, 0x20
    xor ah, ah
.rvx_store:
    mov [di+4], ax

    ; downward velocity so it comes in from the top
    call rand
    mov al, ah
    and al, 0x3F
    or al, 0x20
    xor ah, ah
    mov [di+6], ax

    ; old positions
    mov ax, [di]
    shr ax, 8
    mov [di+8], ax
    mov ax, [di+2]
    shr ax, 8
    mov [di+10], ax

    ; random color from ALL 15 visible VGA colors (0x01..0x0F)
    call rand
    mov al, ah
    and al, 0x0F
    jnz .color_ok
    mov al, 0x01
.color_ok:
    mov [di+12], al
    mov byte [di+13], 0

    inc word [ball_count]
.spawn_done:
    ret

; ---------------------------------------------------------
; check_ground_spawn - when every ball is grounded and there are at least 5,
; spawn one new ball from the top once per settle cycle
; ---------------------------------------------------------
check_ground_spawn:
    push ax
    push bx
    push cx
    push si

    mov ax, [ball_count]
    cmp ax, 5
    jb .rearm

    mov cx, ax
    mov si, balls_data
.check_loop:
    cmp byte [si+13], 1
    jne .rearm
    add si, BALL_STRIDE
    loop .check_loop

    ; all balls are grounded
    cmp byte [ground_spawn_armed], 0
    je .done
    call spawn_top_ball
    mov byte [ground_spawn_armed], 0
    jmp .done

.rearm:
    mov byte [ground_spawn_armed], 1

.done:
    pop si
    pop cx
    pop bx
    pop ax
    ret

; ---------------------------------------------------------
; rand - LCG pseudo-random, returns 16-bit value in AX
; ---------------------------------------------------------
rand:
    mov ax, [rand_seed]
    mov bx, 1103515245
    mul bx              ; DX:AX = AX * BX
    add ax, 12345
    mov [rand_seed], ax
    ret

; ---------------------------------------------------------
; sound_update - stop the PC speaker once the 0.1s window expires
; ---------------------------------------------------------
sound_update:
    push ax
    cmp byte [sound_active], 0
    je .done
    mov ax, [tick_counter]
    cmp ax, [sound_off_tick]
    jb .done
    call speaker_off
    mov byte [sound_active], 0
.done:
    pop ax
    ret

; ---------------------------------------------------------
; speaker_off - silence PC speaker (clear bits 0 and 1 on port 0x61)
; ---------------------------------------------------------
speaker_off:
    push ax
    in al, 0x61
    and al, 0xFC
    out 0x61, al
    pop ax
    ret

; ---------------------------------------------------------
; play_ground_note - choose a random low note and start the speaker
; ---------------------------------------------------------
play_ground_note:
    push ax
    push bx
    push dx
    call speaker_off
    call rand
    mov bl, al
    and bl, 0x0F
    cmp bl, NOTE_COUNT
    jb .idx_ok
    xor bl, bl
.idx_ok:
    xor bh, bh
    shl bx, 1
    mov dx, [note_divisors + bx]
    call speaker_start_from_dx
    mov ax, [tick_counter]
    add ax, 6               ; about 0.1s at 60Hz
    mov [sound_off_tick], ax
    mov byte [sound_active], 1
    pop dx
    pop bx
    pop ax
    ret

; ---------------------------------------------------------
; play_space_note - play a short B5 beep for about 0.05s
; ---------------------------------------------------------
play_space_note:
    push ax
    push dx
    call speaker_off
    mov dx, 1208            ; B5 / ~987.8 Hz
    call speaker_start_from_dx
    mov ax, [tick_counter]
    add ax, 3               ; about 0.05s at 60Hz
    mov [sound_off_tick], ax
    mov byte [sound_active], 1
    pop dx
    pop ax
    ret

; ---------------------------------------------------------
; speaker_start_from_dx - program PIT channel 2 using DX divisor
; ---------------------------------------------------------
speaker_start_from_dx:
    push ax
    mov al, 0xB6            ; PIT channel 2, lobyte/hibyte, mode 3
    out 0x43, al
    mov al, dl
    out 0x42, al            ; divisor low byte
    mov al, dh
    out 0x42, al            ; divisor high byte

    in al, 0x61
    or al, 0x03
    out 0x61, al
    pop ax
    ret

; ---------------------------------------------------------
; wait_vsync - Wait for VGA vertical retrace (port 0x3DA)
; Prevents tearing by syncing writes to display refresh
; ---------------------------------------------------------
wait_vsync:
    push dx
    push ax
    mov dx, 0x3DA
    ; Wait for any current retrace to END
.wv_end:
    in al, dx
    test al, 8                ; bit 3 = vertical retrace
    jnz .wv_end
    ; Wait for NEXT retrace to START
.wv_start:
    in al, dx
    test al, 8
    jz .wv_start
    pop ax
    pop dx
    ret

; ---------------------------------------------------------
; IRQ0 handler
; ---------------------------------------------------------
irq0_handler:
    push ax
    inc word [cs:tick_counter]
    mov al, 0x20
    out 0x20, al
    pop ax
    iret

; ---------------------------------------------------------
; mouse_cmd
; ---------------------------------------------------------
mouse_cmd:
    push bx
    mov bl, al
    mov cx, 0x0800
.mc_wait:
    in al, 0x64
    test al, 2
    loopnz .mc_wait
    jnz .mc_timeout
    mov al, 0xD4
    out 0x64, al
    mov cx, 0x0800
.mc_wait2:
    in al, 0x64
    test al, 2
    loopnz .mc_wait2
    jnz .mc_timeout
    mov al, bl
    out 0x60, al
    mov cx, 0x2000
.mc_ack:
    in al, 0x64
    test al, 1
    loopz .mc_ack
    jz .mc_timeout
    in al, 0x60
    pop bx
    ret
.mc_timeout:
    xor al, al
    pop bx
    ret

; ---------------------------------------------------------
; mouse_init
; ---------------------------------------------------------
mouse_init:
    push ax
    push cx
    call .mw
    mov al, 0xAD
    out 0x64, al
    mov al, 0xA7
    out 0x64, al
    mov cx, 0x0400
.mi_flush:
    in al, 0x64
    test al, 1
    jz .mi_flush_done
    in al, 0x60
    loop .mi_flush
.mi_flush_done:
    mov al, 0xF6
    call mouse_cmd
    mov al, 0xF3
    call mouse_cmd
    mov al, 100
    call mouse_cmd
    call .mw
    mov al, 0xA8
    out 0x64, al
    mov al, 0xF4
    call mouse_cmd
    call .mw
    mov al, 0xAE
    out 0x64, al
    pop cx
    pop ax
    ret
.mw:
    push ax
    push cx
    mov cx, 0x0800
.mw_loop:
    in al, 0x64
    test al, 2
    loopnz .mw_loop
    pop cx
    pop ax
    ret

; ---------------------------------------------------------
; mouse_poll - Read pending mouse data with timeout resync
; ---------------------------------------------------------
mouse_poll:
    push ax
    push bx
    push cx
    mov cx, 32                  ; max bytes to read per call (prevents infinite loop)
.mp_loop:
    dec cx
    jz .mp_resync_all           ; too many bytes without completing = desynced
    in al, 0x64
    mov bl, al
    test al, 1
    jz .mp_done
    test bl, 0x20
    jz .mp_skip
    in al, 0x60
    mov bl, [mouse_pkt_state]
    cmp bl, 0
    je .mp_byte0
    cmp bl, 1
    je .mp_byte1
    cmp bl, 2
    je .mp_byte2
    mov byte [mouse_pkt_state], 0
    jmp .mp_loop
.mp_skip:
    in al, 0x60
    jmp .mp_loop
.mp_byte0:
    test al, 0x08
    jz .mp_loop                 ; not a valid byte0, skip it
    mov [mouse_status], al
    and al, 7
    mov [mouse_buttons], al
    mov byte [mouse_pkt_state], 1
    jmp .mp_loop
.mp_byte1:
    cbw
    shl ax, MOUSE_RAW_SHIFT
    mov bx, [mouse_target_x]
    add ax, bx
    cmp ax, 0
    jge .mp_xok1
    xor ax, ax
.mp_xok1:
    cmp ax, WIDTH * 256 - 1
    jbe .mp_xok2
    mov ax, WIDTH * 256 - 1
.mp_xok2:
    mov word [mouse_target_x], ax
    mov byte [mouse_pkt_state], 2
    jmp .mp_loop
.mp_byte2:
    cbw
    shl ax, MOUSE_RAW_SHIFT
    neg ax
    mov bx, [mouse_target_y]
    add ax, bx
    cmp ax, 0
    jge .mp_yok1
    xor ax, ax
.mp_yok1:
    cmp ax, HEIGHT * 256 - 1
    jbe .mp_yok2
    mov ax, HEIGHT * 256 - 1
.mp_yok2:
    mov word [mouse_target_y], ax
    mov byte [mouse_pkt_state], 0
    jmp .mp_loop
.mp_resync_all:
    mov byte [mouse_pkt_state], 0
.mp_done:
    pop cx
    pop bx
    pop ax
    ret


; ---------------------------------------------------------
; smooth_mouse - Ease the visible cursor toward the raw target
; ---------------------------------------------------------
smooth_mouse:
    push ax

    ; X: move 1/4 of the remaining distance per frame
    mov ax, [mouse_target_x]
    sub ax, [mouse_x]
    sar ax, MOUSE_SMOOTH_SHIFT
    add word [mouse_x], ax
    mov ax, [mouse_x]
    cmp ax, 0
    jge .sx_ok1
    xor ax, ax
.sx_ok1:
    cmp ax, WIDTH * 256 - 1
    jbe .sx_ok2
    mov ax, WIDTH * 256 - 1
.sx_ok2:
    mov word [mouse_x], ax

    ; Y: same smoothing
    mov ax, [mouse_target_y]
    sub ax, [mouse_y]
    sar ax, MOUSE_SMOOTH_SHIFT
    add word [mouse_y], ax
    mov ax, [mouse_y]
    cmp ax, 0
    jge .sy_ok1
    xor ax, ax
.sy_ok1:
    cmp ax, HEIGHT * 256 - 1
    jbe .sy_ok2
    mov ax, HEIGHT * 256 - 1
.sy_ok2:
    mov word [mouse_y], ax

    pop ax
    ret

; ---------------------------------------------------------
; apply_drag_fling - Keep only meaningful swipe momentum on release
; ---------------------------------------------------------

; ---------------------------------------------------------
; shape_swipe_velocity - turn raw swipe speed into gentler launch bands
; Input: AX = signed velocity
; Output: AX = shaped signed velocity
; Clobbers: BX, DX
; ---------------------------------------------------------
shape_swipe_velocity:
    push bx
    push cx
    push dx

    mov cx, ax              ; preserve the original sign
    mov bx, ax
    test bx, bx
    jns .abs_ok
    neg bx
.abs_ok:
    cmp bx, SWIPE_SLOW_LIMIT
    jb .slow
    cmp bx, SWIPE_NORMAL_LIMIT
    jb .normal
    cmp bx, SWIPE_LITTLE_FAST_LIMIT
    jb .little_fast
    cmp bx, SWIPE_BIT_FAST_LIMIT
    jb .bit_fast

    ; Fast swipe: cap to the top band so it never gets explosive
    mov ax, SWIPE_BIT_FAST_LIMIT
    test cx, cx
    jns .done
    neg ax
    jmp .done

.slow:
    sar ax, 1
    jmp .done

.normal:
    ; unchanged
    jmp .done

.little_fast:
    mov dx, ax
    sar dx, 2
    add ax, dx
    jmp .cap

.bit_fast:
    mov dx, ax
    sar dx, 1
    add ax, dx

.cap:
    mov bx, SWIPE_BIT_FAST_LIMIT
    cmp ax, bx
    jle .cap_neg
    mov ax, bx
    jmp .done
.cap_neg:
    mov bx, -SWIPE_BIT_FAST_LIMIT
    cmp ax, bx
    jge .done
    mov ax, bx

.done:
    pop dx
    pop cx
    pop bx
    ret

apply_drag_fling:
    push ax
    push bx
    push dx
    push si

    movzx si, byte [mouse_drag_idx]
    mov ax, si
    mov dx, BALL_STRIDE
    mul dx
    add ax, balls_data
    mov si, ax

    ; Shape the swipe into gentler launch bands:
    ; slow -> slow, normal -> unchanged, fast -> capped lower
    mov ax, [mouse_drag_vx]
    call shape_swipe_velocity
    mov [si+4], ax

    mov ax, [mouse_drag_vy]
    call shape_swipe_velocity
    mov [si+6], ax

    ; Keep the dragged ball's physics state in sync until release
    mov ax, [si+4]
    mov [mouse_drag_vx], ax
    mov ax, [si+6]
    mov [mouse_drag_vy], ax

.done:
    pop si
    pop dx
    pop bx
    pop ax
    ret


; ---------------------------------------------------------
; write_num_u16 - Write AX as unsigned decimal at ES:DI
; Returns DI updated past last digit
; ---------------------------------------------------------
write_num_u16:
    push ax
    push bx
    push cx
    push dx
    xor cx, cx              ; digit count
    mov bx, 10
.wnu_div:
    xor dx, dx
    div bx                  ; AX=quotient, DX=remainder
    push dx                 ; save digit
    inc cx
    test ax, ax
    jnz .wnu_div
.wnu_write:
    pop dx
    add dl, '0'
    mov dh, 0x4F
    mov [es:di], dx
    add di, 2
    dec cx
    jnz .wnu_write
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; ---------------------------------------------------------
; write_num_s16 - Write AX as signed decimal at ES:DI
; Returns DI updated past last digit
; ---------------------------------------------------------
write_num_s16:
    push ax
    test ax, ax
    jns .wns_pos
    ; negative: write '-' and negate
    mov word [es:di], 0x4F00 + '-'
    add di, 2
    neg ax
.wns_pos:
    call write_num_u16
    pop ax
    ret

; ---------------------------------------------------------
; write_hex_byte - Write AL as 2-digit hex at ES:DI
; Returns DI updated
; ---------------------------------------------------------
write_hex_byte:
    push ax
    push cx
    mov cl, al
    ; high nibble
    shr al, 4
    call .wh_hex_digit
    ; low nibble
    mov al, cl
    and al, 0x0F
    call .wh_hex_digit
    pop cx
    pop ax
    ret
.wh_hex_digit:
    cmp al, 10
    jb .wh_digit
    add al, 'A' - 10
    jmp .wh_store
.wh_digit:
    add al, '0'
.wh_store:
    mov ah, 0x4F
    mov [es:di], ax
    add di, 2
    ret

; ---------------------------------------------------------
; calibrate_cpu - Measure CPU speed using RDTSC + PIT
; Safe: checks CPUID/TSC support first, skips if unavailable
; ---------------------------------------------------------
calibrate_cpu:
    push ax
    push bx
    push cx
    push dx

    ; Default: unknown CPU
    mov word [cpu_mhz], 0
    mov word [cpu_frac], 0

    ; Check CPUID support via EFLAGS bit 21 (ID flag)
    pushfd
    pop eax
    mov edx, eax
    xor eax, 0x00200000     ; flip bit 21 (ID)
    push eax
    popfd
    pushfd
    pop eax
    push edx
    popfd                   ; restore original EFLAGS
    xor eax, edx
    test eax, 0x00200000
    jz .no_cpuid            ; CPUID not supported

    ; Prefer CPUID leaf 16h base frequency when available.
    ; This gives the nominal/base clock in MHz on Intel CPUs.
    mov eax, 0x16
    cpuid
    test eax, eax
    jz .try_tsc
    mov [cpu_mhz], ax
    mov word [cpu_frac], 0
    jmp .done

.try_tsc:
    ; Check TSC support: CPUID leaf 1, EDX bit 4
    mov eax, 1
    cpuid
    test edx, 0x00000010    ; bit 4 = TSC
    jz .done

    ; TSC supported - calibrate using PIT tick
    mov ax, [tick_counter]
.cc_w1:
    cmp ax, [tick_counter]
    je .cc_w1

    rdtsc
    mov [tsc_cal_lo], eax

    mov ax, [tick_counter]
    inc ax
.cc_w2:
    cmp ax, [tick_counter]
    ja .cc_w2

    rdtsc
    sub eax, [tsc_cal_lo]   ; eax = cycles per PIT tick

    ; MHz = delta * 60 / 1000000  (PIT reprogrammed to 60 Hz)
    mov ebx, eax
    mov ecx, 60
    mul ecx
    mov ecx, 1000000
    div ecx
    mov [cpu_mhz], ax

    ; Fractional (2 digits)
    mov eax, edx
    mov ecx, 100
    mul ecx
    mov ecx, 1000000
    div ecx
    mov [cpu_frac], ax

.done:
.no_cpuid:
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; ---- Data ----
align 2
fps_label:       db "FPS: "
balls_label:     db "Balls: "
cpu_label:       db "CPU:"
mhz_label:       db "MHz "
ghz_label:       db "GHz "
cpf_label:       db "CPF:"
spc_label:       db "SPC:"
dbg_bounce_label: db "Bounce:"
dbg_auto_label:   db " Auto:"
dbg_grav_label:   db " Grav:"
dbg_mouse_label:  db " Mouse:"
dbg_help_label:   db "ENTER=pause CTRL+ENT=auto TAB=debug ESC=reset SPACE=add"
dbg_help_len      equ $ - dbg_help_label

sound_active:   db 0
sound_off_tick: dw 0

NOTE_COUNT     equ 13
note_divisors: dw 18243, 17219, 16252, 15340, 14479, 13667, 12899, 12175, 11492, 10847, 10238, 9664, 9121

balls_data:  times MAX_BALLS * BALL_STRIDE db 0

ball_count:  dw 1
bounce_enabled: db 1
auto_bounce:   db 0            ; 1=forever-bounce mode (Ctrl+Enter)
debug_enabled: db 0            ; 1=show debug panel (Tab)
grav_display:  db GRAVITY      ; for display in hex

cpu_mhz:       dw 0            ; CPU speed integer MHz
cpu_frac:      dw 0            ; CPU speed fractional .XX MHz
cpu_cpt:       dd 0            ; CPU cycles per PIT tick
cpu_cpf:       dw 0            ; CPU cycles per frame (measured)
cpu_cpf_est:   dd 0            ; estimated cycles per frame
tsc_cal_lo:    dd 0            ; TSC calibration scratch
tsc_frame_lo:  dw 0            ; TSC frame start (low16)
tsc_frame_hi:  dw 0            ; TSC frame start (high16)
cpu_calibrated: db 0            ; one-time deferred CPU calibration flag

tick_counter: dw 0
fps_frames:   dw 0
fps_timer:    dw 0
fps_display:  dw 0
ps_frames:    dw 0

mouse_x:        dw 0
mouse_y:        dw 0
mouse_target_x:  dw 0
mouse_target_y:  dw 0
mouse_buttons:  db 0
mouse_dragging: db 0
mouse_drag_idx: db 0
mouse_status:   db 0
mouse_pkt_state: db 0
mouse_last_target_x: dw 0
mouse_last_target_y: dw 0
mouse_drag_vx:   dw 0
mouse_drag_vy:   dw 0
old_mouse_x:    dw 0
old_mouse_y:    dw 0
rand_seed:      dw 0

ground_spawn_armed: db 1

frame:     dw 0

bios_irq0_off: dw 0
bios_irq0_seg: dw 0

times 32*512 - ($ - $$) db 0