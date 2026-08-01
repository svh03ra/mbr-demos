; Coin Game stage 2. Mode 13h is used with only palette indexes 0..15.
[bits 16]
[org 0x0600]
[CPU 186]

%define VGA_SEG        0xA000
%define BACKBUFFER_SEG 0x1000
%define STATE_BEGIN 0
%define STATE_PLAY  1
%define STATE_WIN   2
%define STATE_LOSE  3
%define SQUEEZE_ACTIVE_TICKS   91
%define SQUEEZE_COOLDOWN_TICKS 292

; Debug Mode (debugging purposes)
debug          db 0

start:
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7A00
    cld
    sti
    call debug_boot_preflight
    jc boot_hang
    cmp byte [debug], 0
    je .no_boot_wait
    call wait_for_boot_debug
.no_boot_wait:
    call init_graphics_mode
    call set_palette
    call get_font
    mov byte [lives], 3
    mov byte [level], 1
    mov byte [state], STATE_BEGIN
    call reset_oneup_session
    call seed_random
    call install_keyboard
    call setup_level
    call bios_tick
    mov [last_tick], dx
    jmp main_loop

boot_hang:
    cli
.boot_halt:
    hlt
    jmp .boot_halt

main_loop:
    ; Held-key movement runs every displayed frame, independently of the BIOS
    ; typematic delay. Timed game logic catches up by the exact elapsed BIOS
    ; tick count so slow machines do not make the HUD timer run incorrectly.
    call poll_keyboard
    call bios_tick
    mov ax, dx
    sub ax, [last_tick]
    jz .render
    mov [last_tick], dx
    cmp ax, 6
    jbe .ticks_ok
    mov ax, 6
.ticks_ok:
    mov cx, ax
.tick_loop:
    push cx
    call update
    pop cx
    loop .tick_loop
.render:
    call render
    call present_frame
    jmp main_loop

; ----- game state ----------------------------------------------------------
update:
    cmp byte [seed_ui_active], 0
    jne .done
    ; Player movement is tied to the 18.2 Hz BIOS clock rather than render
    ; speed. This gives the same responsive speed on 86Box and real PCs.
    call update_invincible_blink
    call update_sound
    call update_player_motion
    cmp byte [state], STATE_BEGIN
    je .begin
    cmp byte [state], STATE_PLAY
    je .play
    cmp byte [state], STATE_WIN
    je .win
    ret
.begin:
    dec word [begin_ticks]
    jnz .done
    mov byte [state], STATE_PLAY
    jmp .done
.play:
    call update_squeeze_mode
    call animate_coins
    call update_timer
    cmp byte [state], STATE_PLAY
    jne .done
    call update_skulls
    cmp byte [state], STATE_PLAY
    jne .done
    call update_oneup
    cmp byte [state], STATE_PLAY
    jne .done
    call collect_coins
    jnc .done
    ; Finishing the coins completes one attempt/round. Earlier versions
    ; skipped directly to the next level, so the documented attempt counts
    ; never existed. Regenerate all objects for each remaining attempt.
    mov al, [attempt_current]
    cmp al, [attempt_total]
    jae .level_complete
    inc byte [attempt_current]
    call setup_round
    mov byte [state], STATE_BEGIN
    jmp .done
.level_complete:
    inc byte [level]
    cmp byte [level], 6
    jb .next_level
    mov byte [state], STATE_WIN
    jmp .done
.next_level:
    call setup_level
    mov byte [state], STATE_BEGIN
    jmp .done
.win:
    inc byte [wave_tick]
.done:
    ret

poll_keyboard:
    cmp byte [seed_ui_active], 0
    je .game_keys
    call process_seed_ui_keys
    ret

.game_keys:
    ; Enter is edge-triggered so holding it cannot repeatedly restart.
    cmp byte [key_enter], 0
    je .released_enter
    cmp byte [enter_latch], 0
    jne .check_space
    mov byte [enter_latch], 1
    cmp byte [state], STATE_WIN
    jne .lose_enter
    mov byte [level], 1
    mov byte [lives], 3
    jmp .restart
.lose_enter:
    cmp byte [state], STATE_LOSE
    jne .check_space
    mov byte [lives], 3
    mov byte [level], 1
.restart:
    call reset_oneup_session
    call setup_level
    mov byte [state], STATE_BEGIN
    ret
.released_enter:
    mov byte [enter_latch], 0

.check_space:
    cmp byte [key_space], 0
    je .space_released
    cmp byte [space_latch], 0
    jne .debug_keys
    mov byte [space_latch], 1
    cmp byte [state], STATE_PLAY
    jne .debug_keys
    call try_activate_squeeze
    jmp .debug_keys
.space_released:
    mov byte [space_latch], 0

.debug_keys:
    cmp byte [debug], 0
    je .done
    cmp byte [key_f1], 0
    je .f2
    mov byte [key_f1], 0
    mov byte [state], STATE_LOSE
    ret
.f2:
    cmp byte [key_f2], 0
    je .f3
    mov byte [key_f2], 0
    mov byte [state], STATE_WIN
    ret
.f3:
    cmp byte [key_f3], 0
    je .n1
    mov byte [key_f3], 0
    mov byte [oneup_debug_mode], 1
    call spawn_oneup
    ret
.n1:
    cmp byte [key_1], 0
    je .n2
    mov byte [key_1], 0
    mov byte [level], 1
    call setup_level
    mov byte [state], STATE_BEGIN
    ret
.n2:
    cmp byte [key_2], 0
    je .n3
    mov byte [key_2], 0
    mov byte [level], 2
    call setup_level
    mov byte [state], STATE_BEGIN
    ret
.n3:
    cmp byte [key_3], 0
    je .n4
    mov byte [key_3], 0
    mov byte [level], 3
    call setup_level
    mov byte [state], STATE_BEGIN
    ret
.n4:
    cmp byte [key_4], 0
    je .n5
    mov byte [key_4], 0
    mov byte [level], 4
    call setup_level
    mov byte [state], STATE_BEGIN
    ret
.n5:
    cmp byte [key_5], 0
    je .f4
    mov byte [key_5], 0
    mov byte [level], 5
    call setup_level
    mov byte [state], STATE_BEGIN
    ret
.f4:
    cmp byte [key_f4], 0
    je .f5
    mov byte [key_f4], 0
    xor byte [invincible], 1
    mov byte [invincible_blink], 0
    ret
.f5:
    cmp byte [key_f5], 0
    je .done
    mov byte [key_f5], 0
    call open_seed_ui
.done:
    ret

try_activate_squeeze:
    cmp byte [player_squeeze_active], 0
    jne .done
    cmp word [player_squeeze_cooldown], 0
    jne .done
    mov byte [player_squeeze_active], 1
    mov byte [player_box_size], 16
    mov byte [player_step], 6
    mov word [player_squeeze_ticks], SQUEEZE_ACTIVE_TICKS
    mov cx, 880
    mov dx, 1108
    call play_tone2
.done:
    ret

; 0.2 second (3.64 tick) visibility toggler for debug invincibility.
update_invincible_blink:
    cmp byte [invincible], 0
    je .done
    inc byte [invincible_blink]
    cmp byte [invincible_blink], 4
    jb .done
    mov byte [invincible_blink], 0
.done:
    ret

update_squeeze_mode:
    cmp byte [player_squeeze_active], 0
    je .cooldown
    dec word [player_squeeze_ticks]
    jnz .done
    mov byte [player_squeeze_active], 0
    mov byte [player_box_size], 32
    mov byte [player_step], 4
    ; Clamp X if squeeze ended at right edge (was 304 max, now 288 max)
    mov ax, [player_x]
    mov bl, 32
    xor bh, bh
    mov cx, 320
    sub cx, bx
    cmp ax, cx
    jbe .squeeze_clamped
    mov ax, cx
    mov [player_x], ax
.squeeze_clamped:
    mov word [player_squeeze_cooldown], SQUEEZE_COOLDOWN_TICKS
    ret
.cooldown:
    cmp word [player_squeeze_cooldown], 0
    je .done
    dec word [player_squeeze_cooldown]
.done:
    ret

update_player_motion:
    cmp byte [state], STATE_PLAY
    jne .done
    cmp byte [key_up], 0
    je .down
    mov ax, [player_x]
    mov [next_x], ax
    mov ax, [player_y]
    sub ax, [player_step]
    cmp ax, 28
    jae .try_up
    mov ax, 28
.try_up:
    mov [next_y], ax
    call try_player_position
    jmp .horiz
.down:
    cmp byte [key_down], 0
    je .horiz
    mov ax, [player_x]
    mov [next_x], ax
    mov ax, [player_y]
    add ax, [player_step]
    mov bl, [player_box_size]
    xor bh, bh
    mov cx, 200
    sub cx, bx
    cmp ax, cx
    jbe .try_down
    mov ax, cx
.try_down:
    mov [next_y], ax
    call try_player_position
.horiz:
    cmp byte [key_left], 0
    je .right
    mov byte [facing], 1
    mov ax, [player_x]
    cmp ax, 2
    jae .left_step
    xor ax, ax
    jmp .left_x
.left_step:
    sub ax, [player_step]
.left_x:
    mov [next_x], ax
    mov ax, [player_y]
    mov [next_y], ax
    call try_player_position
    jmp .done
.right:
    cmp byte [key_right], 0
    je .done
    mov byte [facing], 0
    mov ax, [player_x]
    add ax, [player_step]
    mov bl, [player_box_size]
    xor bh, bh
    mov cx, 320
    sub cx, bx
    cmp ax, cx
    jbe .right_x
    mov ax, cx
.right_x:
    mov [next_x], ax
    mov ax, [player_y]
    mov [next_y], ax
    call try_player_position
.done:
    ret

try_player_position:
    ; Invincibility also ghosts the player through brick walls.
    cmp byte [invincible], 0
    jne .accept
    call hit_brick
    jc .blocked
.accept:
    mov ax, [next_x]
    ; Clamp X to valid screen range [0 .. 320 - player_box_size]
    mov bl, [player_box_size]
    xor bh, bh
    mov cx, 320
    sub cx, bx
    cmp ax, cx
    jbe .check_left
    mov ax, cx
.check_left:
    test ax, ax
    jns .store_x
    xor ax, ax
.store_x:
    mov [player_x], ax
    mov ax, [next_y]
    ; Clamp Y to valid screen range [28 .. 200 - player_box_size]
    mov bl, [player_box_size]
    xor bh, bh
    mov cx, 200
    sub cx, bx
    cmp ax, cx
    jbe .check_top
    mov ax, cx
.check_top:
    cmp ax, 28
    jae .store_y
    mov ax, 28
.store_y:
    mov [player_y], ax
.blocked:
    ret

install_keyboard:
    cli
    xor ax, ax
    mov es, ax
    mov word [es:9*4], keyboard_isr
    mov word [es:9*4+2], 0
    ; Discard any stale controller byte before enabling our handler.
    in al, 0x64
    test al, 1
    jz .ready
    in al, 0x60
.ready:
    sti
    ret

keyboard_isr:
    push ax
    push bx
    push ds
    xor ax, ax
    mov ds, ax
    in al, 0x60
    mov bl, al
    cmp al, 0xE0
    jne .decode
    mov byte [key_e0], 1
    jmp .ack
.decode:
    and al, 0x7F
    mov ah, 1
    test bl, 0x80
    jz .value_ready
    xor ah, ah
.value_ready:
    cmp al, 0x48
    jne .not_up
    mov [key_up], ah
    jmp .clear_e0
.not_up:
    cmp al, 0x50
    jne .not_down
    mov [key_down], ah
    jmp .clear_e0
.not_down:
    cmp al, 0x4B
    jne .not_left
    mov [key_left], ah
    jmp .clear_e0
.not_left:
    cmp al, 0x4D
    jne .not_right
    mov [key_right], ah
    jmp .clear_e0
.not_right:
    cmp al, 0x1C
    jne .not_space
    mov [key_enter], ah
    jmp .clear_e0
.not_space:
    cmp al, 0x39
    jne .not_backspace
    mov [key_space], ah
    jmp .clear_e0
.not_backspace:
    cmp al, 0x0E
    jne .not_f1
    mov [key_backspace], ah
    jmp .clear_e0
.not_f1:
    cmp al, 0x3B
    jne .not_f2
    mov [key_f1], ah
    jmp .clear_e0
.not_f2:
    cmp al, 0x3C
    jne .not_f3
    mov [key_f2], ah
    jmp .clear_e0
.not_f3:
    cmp al, 0x3D
    jne .not_num1
    mov [key_f3], ah
    jmp .clear_e0
.not_num1:
    cmp al, 0x02
    jne .not_num2
    mov [key_1], ah
    jmp .clear_e0
.not_num2:
    cmp al, 0x03
    jne .not_num3
    mov [key_2], ah
    jmp .clear_e0
.not_num3:
    cmp al, 0x04
    jne .not_num4
    mov [key_3], ah
    jmp .clear_e0
.not_num4:
    cmp al, 0x05
    jne .not_num5
    mov [key_4], ah
    jmp .clear_e0
.not_num5:
    cmp al, 0x06
    jne .not_num6
    mov [key_5], ah
    jmp .clear_e0
.not_num6:
    cmp al, 0x07
    jne .not_num7
    mov [key_6], ah
    jmp .clear_e0
.not_num7:
    cmp al, 0x08
    jne .not_num8
    mov [key_7], ah
    jmp .clear_e0
.not_num8:
    cmp al, 0x09
    jne .not_num9
    mov [key_8], ah
    jmp .clear_e0
.not_num9:
    cmp al, 0x0A
    jne .not_num0
    mov [key_9], ah
    jmp .clear_e0
.not_num0:
    cmp al, 0x0B
    jne .not_a
    mov [key_0], ah
    jmp .clear_e0
.not_a:
    cmp al, 0x1E
    jne .not_b
    mov [key_a], ah
    jmp .clear_e0
.not_b:
    cmp al, 0x30
    jne .not_c
    mov [key_b], ah
    jmp .clear_e0
.not_c:
    cmp al, 0x2E
    jne .not_d
    mov [key_c], ah
    jmp .clear_e0
.not_d:
    cmp al, 0x20
    jne .not_e
    mov [key_d], ah
    jmp .clear_e0
.not_e:
    cmp al, 0x12
    jne .not_f
    mov [key_e], ah
    jmp .clear_e0
.not_f:
    cmp al, 0x21
    jne .not_f4
    mov [key_f], ah
    jmp .clear_e0
.not_f4:
    cmp al, 0x3E
    jne .not_f5
    mov [key_f4], ah
    jmp .clear_e0
.not_f5:
    cmp al, 0x3F
    jne .clear_e0
    mov [key_f5], ah
.clear_e0:
    mov byte [key_e0], 0
.ack:
    ; Controller acknowledge pulse (harmless on AT-compatible 8042s).
    in al, 0x61
    mov ah, al
    or al, 0x80
    out 0x61, al
    mov al, ah
    out 0x61, al
    mov al, 0x20
    out 0x20, al
    pop ds
    pop bx
    pop ax
    iret

animate_coins:
    inc byte [coin_tick]
    cmp byte [coin_tick], 3              ; approximately 0.15 seconds
    jb .done
    mov byte [coin_tick], 0
    inc byte [coin_frame]
    cmp byte [coin_frame], 12
    jb .done
    mov byte [coin_frame], 0
.done:
    ret

update_timer:
    ; Debug invincibility freezes the countdown until toggled back off.
    cmp byte [invincible], 0
    jne .done
    inc byte [timer_tick]
    cmp byte [timer_tick], 18
    jb .done
    mov byte [timer_tick], 0
    dec byte [seconds_left]
    jnz .done
    call lose_life
.done:
    ret

update_skulls:
    cmp byte [hurt_cooldown], 0
    je .pace
    dec byte [hurt_cooldown]
    ret
.pace:
    ; Move only every second BIOS tick. The player moves four pixels per tick,
    ; while skulls move two pixels on one axis, leaving room to dodge.
    inc byte [skull_move_tick]
    cmp byte [skull_move_tick], 2
    jb .done
    mov byte [skull_move_tick], 0
    xor bx, bx
.each:
    cmp bl, [skull_count]
    jae .done
    mov si, bx
    shl si, 1

    ; Choose the axis with the larger distance. Try the other axis if a brick
    ; blocks the preferred route, so skulls navigate around walls rather than
    ; passing through them or pinning the player against a barrier.
    mov ax, [player_x]
    sub ax, [skull_x+si]
    jns .absx
    neg ax
.absx:
    mov dx, ax
    mov ax, [player_y]
    sub ax, [skull_y+si]
    jns .absy
    neg ax
.absy:
    cmp dx, ax
    jb .try_y_first
    call skull_try_x
    jnc .check
    call skull_try_y
    jmp .check
.try_y_first:
    call skull_try_y
    jnc .check
    call skull_try_x
.check:
    call skull_hits_player
    jnc .next
    ; Invincibility ignores skull collisions only (timer/other deaths remain).
    cmp byte [invincible], 0
    jne .next
    call lose_life
    ret
.next:
    inc bx
    jmp .each
.done:
    ret

; BX is skull index. Carry means the preferred X step was blocked/no step.
; Skulls now ignore brick collision checks so they can move through walls.
skull_try_x:
    mov si, bx
    shl si, 1
    mov ax, [skull_x+si]
    cmp ax, [player_x]
    je .blocked
    ja .left
    add ax, 2
    jmp .candidate
.left:
    sub ax, 2
.candidate:
    mov [skull_x+si], ax
    clc
    ret
.blocked:
    stc
    ret

; BX is skull index. Carry means the preferred Y step was blocked/no step.
skull_try_y:
    mov si, bx
    shl si, 1
    mov ax, [skull_y+si]
    cmp ax, [player_y]
    je .blocked
    ja .up
    add ax, 2
    jmp .candidate
.up:
    sub ax, 2
.candidate:
    mov [skull_y+si], ax
    clc
    ret
.blocked:
    stc
    ret

; Legacy brick-overlap test kept for reference only.
; Skulls no longer use this so they can path through walls.
skull_position_blocked:
    push bx
    xor bx, bx
.loop:
    cmp bl, [brick_count]
    jae .clear
    mov di, bx
    shl di, 1
    mov ax, [skull_next_x]
    add ax, SKULL_HITBOX_X_MARGIN + SKULL_HITBOX_WIDTH - 1
    cmp ax, [brick_x+di]
    jbe .next
    mov ax, [brick_x+di]
    add ax, 16
    mov dx, [skull_next_x]
    add dx, SKULL_HITBOX_X_MARGIN
    cmp dx, ax
    jae .next
    mov ax, [skull_next_y]
    add ax, SKULL_HITBOX_Y_MARGIN + SKULL_HITBOX_HEIGHT - 1
    cmp ax, [brick_y+di]
    jbe .next
    mov ax, [brick_y+di]
    add ax, 16
    mov dx, [skull_next_y]
    add dx, SKULL_HITBOX_Y_MARGIN
    cmp dx, ax
    jae .next
    pop bx
    stc
    ret
.next:
    inc bx
    jmp .loop
.clear:
    pop bx
    clc
    ret

; Carry is set when the final active coin is collected.
collect_coins:
    xor bx, bx
    mov byte [coins_left], 0
.each:
    cmp bl, [coin_count]
    jae .finish
    cmp byte [coin_active+bx], 0
    je .next
    mov si, bx
    shl si, 1
    mov ax, [player_x]
    add ax, 31
    cmp ax, [coin_x+si]
    jbe .keep
    mov ax, [coin_x+si]
    add ax, 16
    cmp [player_x], ax
    jae .keep
    mov ax, [player_y]
    add ax, 31
    cmp ax, [coin_y+si]
    jbe .keep
    mov ax, [coin_y+si]
    add ax, 16
    cmp [player_y], ax
    jae .keep
    mov byte [coin_active+bx], 0
    call play_coin_sound
.keep:
    cmp byte [coin_active+bx], 0
    je .next
    inc byte [coins_left]
.next:
    inc bx
    jmp .each
.finish:
    cmp byte [coins_left], 0
    jne .not_done
    stc
    ret
.not_done:
    clc
    ret

update_oneup:
    ; 1UP exists only in levels 3-5. The countdown is advanced once for every
    ; processed BIOS tick while gameplay is live, and it persists across all
    ; attempts and level transitions from level 3 onward.
    cmp byte [level], 3
    jb .disabled
    cmp byte [oneup_active], 0
    je .respawn
    mov ax, [player_x]
    add ax, 31
    cmp ax, [oneup_x]
    jbe .done
    mov ax, [oneup_x]
    add ax, 16
    cmp [player_x], ax
    jae .done
    mov ax, [player_y]
    add ax, 31
    cmp ax, [oneup_y]
    jbe .done
    mov ax, [oneup_y]
    add ax, 16
    cmp [player_y], ax
    jae .done
    cmp byte [lives], 9
    jae .collected
    inc byte [lives]
.collected:
    mov byte [oneup_active], 0
    call reset_oneup_timer
    ret
.respawn:
    cmp word [oneup_respawn_ticks], 0
    je .spawn
    dec word [oneup_respawn_ticks]
    jnz .done
.spawn:
    call spawn_oneup
.done:
    ret
.disabled:
    ; Levels 1-2 must not run or display an already spawned 1UP. The session
    ; timer remains zero until level 3 is entered.
    mov byte [oneup_active], 0
    mov word [oneup_respawn_ticks], 0
    ret

reset_oneup:
    ; Start the first 2-6 minute countdown only when level 3 is reached.
    ; Thereafter preserve it through every attempt and through levels 4-5.
    cmp byte [level], 3
    jb .disabled
    cmp byte [oneup_active], 0
    jne .done
    cmp word [oneup_respawn_ticks], 0
    jne .done
    call reset_oneup_timer
.done:
    ret
.disabled:
    mov byte [oneup_active], 0
    mov word [oneup_respawn_ticks], 0
    ret

reset_oneup_session:
    mov byte [oneup_active], 0
    mov word [oneup_respawn_ticks], 0
    ret

reset_oneup_timer:
    call random_word
    xor dx, dx
    mov bx, ONEUP_RESPAWN_RANGE
    div bx
    add dx, ONEUP_MIN_TICKS
    mov [oneup_respawn_ticks], dx
    ret

spawn_oneup:
    mov byte [place_tries], 48
.retry:
    call random_x
    cmp ax, ONEUP_EDGE_CLEARANCE
    jae .x_ok
    mov ax, ONEUP_EDGE_CLEARANCE
.x_ok:
    cmp ax, ONEUP_MAX_X
    jbe .x_in_range
    mov ax, ONEUP_MAX_X
.x_in_range:
    and ax, 0xFFF0
    mov [candidate_x], ax
    call random_y
    cmp ax, BRICK_EDGE_CLEARANCE
    jae .y_ok
    mov ax, BRICK_EDGE_CLEARANCE
.y_ok:
    cmp ax, ONEUP_MAX_Y
    jbe .y_in_range
    mov ax, ONEUP_MAX_Y
.y_in_range:
    and ax, 0xFFF0
    mov [candidate_y], ax
    xor bx, bx
.check_bricks:
    cmp bl, [brick_count]
    jae .check_coins
    mov di, bx
    shl di, 1
    mov ax, [candidate_x]
    add ax, 16
    cmp ax, [brick_x+di]
    jbe .next_brick
    mov ax, [brick_x+di]
    add ax, 16
    cmp ax, [candidate_x]
    jbe .next_brick
    mov ax, [candidate_y]
    add ax, 16
    cmp ax, [brick_y+di]
    jbe .next_brick
    mov ax, [brick_y+di]
    add ax, 16
    cmp ax, [candidate_y]
    jbe .next_brick
    jmp .reject
.next_brick:
    inc bx
    jmp .check_bricks
.check_coins:
    xor bx, bx
.coin_loop:
    cmp bl, [coin_count]
    jae .check_skulls
    cmp byte [coin_active+bx], 0
    je .next_coin
    mov di, bx
    shl di, 1
    mov ax, [candidate_x]
    add ax, 16
    cmp ax, [coin_x+di]
    jbe .next_coin
    mov ax, [coin_x+di]
    add ax, 16
    cmp ax, [candidate_x]
    jbe .next_coin
    mov ax, [candidate_y]
    add ax, 16
    cmp ax, [coin_y+di]
    jbe .next_coin
    mov ax, [coin_y+di]
    add ax, 16
    cmp ax, [candidate_y]
    jbe .next_coin
    jmp .reject
.next_coin:
    inc bx
    jmp .coin_loop
.check_skulls:
    xor bx, bx
.skull_loop:
    cmp bl, [skull_count]
    jae .accept
    mov di, bx
    shl di, 1
    ; skull hitbox: x+12..x+35, y+16..y+39 (24x24)
    mov ax, [candidate_x]
    add ax, 16
    mov cx, [skull_x+di]
    add cx, 12
    cmp ax, cx
    jbe .next_skull
    mov ax, [skull_x+di]
    add ax, 36
    cmp ax, [candidate_x]
    jbe .next_skull
    mov ax, [candidate_y]
    add ax, 16
    mov cx, [skull_y+di]
    add cx, 16
    cmp ax, cx
    jbe .next_skull
    mov ax, [skull_y+di]
    add ax, 40
    cmp ax, [candidate_y]
    jbe .next_skull
    jmp .reject
.next_skull:
    inc bx
    jmp .skull_loop
.reject:
    dec byte [place_tries]
    jnz .retry
.accept:
    mov ax, [candidate_x]
    mov [oneup_x], ax
    mov ax, [candidate_y]
    mov [oneup_y], ax
    mov byte [oneup_active], 1
    ret

lose_life:
    call play_hurt_sound
    dec byte [lives]
    jnz .again
    mov byte [state], STATE_LOSE
    ret
.again:
    mov word [player_x], 16
    mov word [player_y], 96
    mov byte [hurt_cooldown], 24
    call reset_level_timer
    mov byte [state], STATE_BEGIN
    mov word [begin_ticks], 55
    ret

reset_level_timer:
    mov byte [timer_tick], 0
    mov al, 15
    cmp byte [level], 1
    jne .not_one
    mov al, 7
    jmp .store
.not_one:
    cmp byte [level], 2
    jne .store
    mov al, 10
.store:
    mov [seconds_left], al
    ret

; Carry if the 32x32 proposed player square overlaps any 16x16 brick.
hit_brick:
    xor bx, bx
.each:
    cmp bl, [brick_count]
    jae .clear
    mov si, bx
    shl si, 1
    mov ax, [next_x]
    mov cl, [player_box_size]
    dec cl
    xor ch, ch
    add ax, cx
    cmp ax, [brick_x+si]
    jbe .next
    mov ax, [brick_x+si]
    add ax, 16
    cmp [next_x], ax
    jae .next
    mov ax, [next_y]
    mov cl, [player_box_size]
    dec cl
    xor ch, ch
    add ax, cx
    cmp ax, [brick_y+si]
    jbe .next
    mov ax, [brick_y+si]
    add ax, 16
    cmp [next_y], ax
    jae .next
    stc
    ret
.next:
    inc bx
    jmp .each
.clear:
    clc
    ret

SKULL_HITBOX_X_MARGIN equ 12
SKULL_HITBOX_Y_MARGIN equ 16
SKULL_HITBOX_WIDTH    equ 24
SKULL_HITBOX_HEIGHT   equ 24

; BX holds the skull index. Carry if its body box touches the player.
skull_hits_player:
    mov si, bx
    shl si, 1
    mov ax, [player_x]
    mov cl, [player_box_size]
    dec cl
    xor ch, ch
    add ax, cx
    mov dx, [skull_x+si]
    add dx, SKULL_HITBOX_X_MARGIN
    cmp ax, dx
    jbe .no
    mov ax, [skull_x+si]
    add ax, SKULL_HITBOX_X_MARGIN + SKULL_HITBOX_WIDTH
    cmp [player_x], ax
    jae .no
    mov ax, [player_y]
    mov cl, [player_box_size]
    dec cl
    xor ch, ch
    add ax, cx
    mov dx, [skull_y+si]
    add dx, SKULL_HITBOX_Y_MARGIN
    cmp ax, dx
    jbe .no
    mov ax, [skull_y+si]
    add ax, SKULL_HITBOX_Y_MARGIN + SKULL_HITBOX_HEIGHT
    cmp [player_y], ax
    jae .no
    stc
    ret
.no:
    clc
    ret

; ----- level creation ------------------------------------------------------
setup_level:
    mov byte [attempt_current], 1
    cmp byte [level], 1
    je .one
    cmp byte [level], 2
    je .two
    cmp byte [level], 3
    je .three
    cmp byte [level], 4
    je .four
    ; Level 5: boss configuration from the brief.
    mov byte [attempt_total], 1
    mov byte [coin_min], 10
    mov byte [coin_span], 7
    mov byte [brick_count], 12
    mov byte [skull_count], 2
    mov byte [seconds_left], 15
    jmp .objects
.one:
    mov byte [attempt_total], 3
    mov byte [coin_min], 5
    mov byte [coin_span], 4
    mov byte [brick_count], 0
    mov byte [skull_count], 0
    mov byte [seconds_left], 7
    jmp .objects
.two:
    mov byte [attempt_total], 5
    mov byte [coin_min], 5
    mov byte [coin_span], 4
    mov byte [brick_count], 6
    mov byte [skull_count], 0
    mov byte [seconds_left], 10
    jmp .objects
.three:
    mov byte [attempt_total], 2
    mov byte [coin_min], 8
    mov byte [coin_span], 7
    mov byte [brick_count], 6
    mov byte [skull_count], 1
    mov byte [seconds_left], 15
    jmp .objects
.four:
    mov byte [attempt_total], 3
    mov byte [coin_min], 10
    mov byte [coin_span], 7
    mov byte [brick_count], 8
    mov byte [skull_count], 2
    mov byte [seconds_left], 15
.objects:
    call setup_round
    ret

setup_round:
    mov word [player_x], 16
    mov word [player_y], 96
    mov byte [facing], 0
    mov byte [coin_frame], 0
    mov byte [coin_tick], 0
    mov byte [timer_tick], 0
    mov byte [skull_move_tick], 0
    mov byte [hurt_cooldown], 0
    mov byte [player_squeeze_active], 0
    mov word [player_squeeze_ticks], 0
    mov word [player_squeeze_cooldown], 0
    mov byte [player_box_size], 32
    mov byte [player_step], 4
    mov byte [oneup_debug_mode], 0
    mov word [begin_ticks], 55
    call reset_level_timer
    call reset_oneup
    call random_word
    xor ah, ah
    mov bl, [coin_span]
    div bl
    add ah, [coin_min]
    mov [coin_count], ah
    call place_bricks
    call place_coins
    call place_skulls
    ; Object layouts change between attempts.  If a 1UP is already visible,
    ; relocate it through the normal collision-safe placement routine so it
    ; cannot become buried inside a newly generated brick, coin, or skull.
    cmp byte [oneup_active], 0
    je .round_done
    call spawn_oneup
.round_done:
    ret

place_coins:
    ; Keep coins in the reachable play area so they never end up tucked
    ; behind the last brick beside the screen edge.
    xor bx, bx
.loop:
    cmp bl, [coin_count]
    jae .done
    mov byte [place_tries], 48
.retry:
    mov si, bx
    shl si, 1
    call random_x
    cmp ax, COIN_EDGE_CLEARANCE
    jae .x_ok
    mov ax, COIN_EDGE_CLEARANCE
.x_ok:
    cmp ax, COIN_MAX_X
    jbe .x_in_range
    mov ax, COIN_MAX_X
.x_in_range:
    and ax, 0xFFF0
    mov [candidate_x], ax
    call random_y
    cmp ax, BRICK_EDGE_CLEARANCE
    jae .y_ok
    mov ax, BRICK_EDGE_CLEARANCE
.y_ok:
    cmp ax, COIN_MAX_Y
    jbe .y_in_range
    mov ax, COIN_MAX_Y
.y_in_range:
    and ax, 0xFFF0
    mov [candidate_y], ax

    ; Reject coins that land on top of an already accepted brick.
    xor cx, cx
.check_old:
    cmp cl, [brick_count]
    jae .accept
    mov di, cx
    shl di, 1
    mov ax, [candidate_x]
    cmp ax, [brick_x+di]
    jne .next_old
    mov ax, [candidate_y]
    cmp ax, [brick_y+di]
    je .reject
.next_old:
    inc cx
    jmp .check_old
.reject:
    dec byte [place_tries]
    jnz .retry
.accept:
    mov ax, [candidate_x]
    mov [coin_x+si], ax
    mov ax, [candidate_y]
    mov [coin_y+si], ax
    mov byte [coin_active+bx], 1
    inc bx
    jmp .loop
.done:
    ret

BRICK_EDGE_CLEARANCE equ 32
BRICK_MAX_X          equ 272
BRICK_MAX_Y          equ 152
COIN_EDGE_CLEARANCE  equ 32
COIN_MAX_X           equ 256
COIN_MAX_Y           equ 152
ONEUP_EDGE_CLEARANCE equ 32
ONEUP_MAX_X          equ 256
ONEUP_MAX_Y          equ 152
ONEUP_MIN_TICKS      equ 2184 ; 2 minutes at ~18.2 BIOS ticks/sec
ONEUP_RESPAWN_RANGE  equ 4369 ; random +0..4368 => approximately 2-6 minutes

place_bricks:
    ; Keep every random brick out of the player's spawn corridor and leave a
    ; 2-brick-wide edge channel.  The player is 32x32, so the level generator
    ; now avoids parking a brick so close to the playfield border that the
    ; player can no longer slip past it.
    xor bx, bx
.loop:
    cmp bl, [brick_count]
    jae .done
    mov byte [place_tries], 48
.retry:
    call random_x
    cmp ax, 96
    jae .x_ok
    add ax, 96
    cmp ax, BRICK_MAX_X
    jbe .x_ok
    mov ax, BRICK_MAX_X
.x_ok:
    and ax, 0xFFF0
    mov [candidate_x], ax
    call random_y
    cmp ax, BRICK_EDGE_CLEARANCE
    jae .y_ok
    mov ax, BRICK_EDGE_CLEARANCE
.y_ok:
    cmp ax, BRICK_MAX_Y
    jbe .y_in_range
    mov ax, BRICK_MAX_Y
.y_in_range:
    and ax, 0xFFF0
    mov [candidate_y], ax

    ; Reject a cell that overlaps an already accepted brick.
    xor cx, cx
.check_old:
    cmp cl, bl
    jae .accept
    mov di, cx
    shl di, 1
    mov ax, [candidate_x]
    cmp ax, [brick_x+di]
    jne .next_old
    mov ax, [candidate_y]
    cmp ax, [brick_y+di]
    je .reject
.next_old:
    inc cx
    jmp .check_old
.reject:
    dec byte [place_tries]
    jnz .retry
.accept:
    mov si, bx
    shl si, 1
    mov ax, [candidate_x]
    mov [brick_x+si], ax
    mov ax, [candidate_y]
    mov [brick_y+si], ax
    inc bx
    jmp .loop
.done:
    ret

place_skulls:
    ; The player always begins on the left.  Spawning a 48x48 skull at x=16
    ; could overlap the player immediately.  Start skulls on the far right
    ; with separated Y positions so the begin countdown is always safe.
    xor bx, bx
.loop:
    cmp bl, [skull_count]
    jae .done
    mov si, bx
    shl si, 1
    cmp bl, 0
    jne .left_side
    mov word [skull_x+si], 256
    jmp .x_ready
.left_side:
    mov word [skull_x+si], 64
.x_ready:
    call random_y
    cmp bl, 0
    je .store_y
    ; Keep the second skull at least 56 pixels away vertically.
    mov dx, [skull_y]
    mov cx, ax
    sub cx, dx
    jns .distance_abs
    neg cx
.distance_abs:
    cmp cx, 56
    jae .store_y
    add ax, 72
    cmp ax, 168
    jbe .store_y
    sub ax, 136
.store_y:
    mov [skull_y+si], ax
    inc bx
    jmp .loop
.done:
    ret

random_x:
    push bx
    call random_word
    xor dx, dx
    mov bx, 288
    div bx
    mov ax, dx
    add ax, 16
    pop bx
    ret
random_y:
    push bx
    call random_word
    xor dx, dx
    mov bx, 136
    div bx
    mov ax, dx
    add ax, 40
    pop bx
    ret
random_word:
    push bx
    mov ax, [rng_seed]
    mov bx, 25173
    mul bx
    add ax, 13849
    mov [rng_seed], ax
    pop bx
    ret
seed_random:
    mov ah, 0
    int 0x1A
    mov [seed], dx
    mov [rng_seed], dx
    ret
bios_tick:
    mov ah, 0
    int 0x1A
    ret

; ----- PC speaker beeps (non-blocking, BIOS-tick driven) -------------------
; The timer chip runs at 1193180 Hz. Each tone is a countdown that the PIT
; reloads with; frequency = 1193180 / countdown.

; 0.1s two-note beep for coin.
play_tone2:
    mov [beep_count1], cx
    mov [beep_count2], dx
    mov byte [beep_pos], 0
    mov byte [beep_ticks], 1
    call speaker_start
    ret

; Longer beep for hurt: 3 ticks per note (~0.3s total).
play_tone2_long:
    mov [beep_count1], cx
    mov [beep_count2], dx
    mov byte [beep_pos], 0
    mov byte [beep_ticks], 3
    call speaker_start
    ret

; Coin collect chime: C6 (1046 Hz) -> E6 (1319 Hz), 0.3s total.
; Queue it while another note is active so overlapping pickups do not truncate
; the second pitch.
play_coin_sound:
    cmp byte [beep_ticks], 0
    jne .queue
    jmp play_coin_sound_start
.queue:
    inc byte [coin_sound_queue]
    ret

play_coin_sound_start:
    mov cx, 1140
    mov dx, 905
    jmp play_tone2

; Lose-life hurt: A3 (220 Hz) -> A2 (110 Hz) pitch-down, 0.3s total.
play_hurt_sound:
    push cx
    push dx
    mov cx, 5424
    mov dx, 10847
    call play_tone2_long
    pop dx
    pop cx
    ret

; Powerup activate: rapid ascending arpeggio (C5→E5→G5→C6) in ~0.1s.
; Uses 4 notes at 1 tick each (~55ms per note, ~0.11s total).
play_powerup_sound:
    mov [beep_count1], word 2273   ; C5  (523 Hz)
    mov [beep_count2], word 1807   ; E5  (659 Hz)
    mov [beep_count3], word 1517   ; G5  (784 Hz)
    mov [beep_count4], word 1140   ; C6  (1046 Hz)
    mov byte [beep_pos], 0
    mov byte [beep_ticks], 1
    call speaker_start
    ret

; Program PIT channel 2 with countdown from beep_count1..4.
speaker_start:
    cmp byte [beep_pos], 0
    je .n0
    cmp byte [beep_pos], 1
    je .n1
    cmp byte [beep_pos], 2
    je .n2
    ; position 3
    mov ax, [beep_count4]
    jmp .program
.n0:
    mov ax, [beep_count1]
    jmp .program
.n1:
    mov ax, [beep_count2]
    jmp .program
.n2:
    mov ax, [beep_count3]
.program:
    mov bx, ax
    mov al, 0xB6
    out 0x43, al
    mov al, bl
    out 0x42, al
    mov al, bh
    out 0x42, al
    ; Enable speaker gate (bits 0,1 of port 61h).
    in al, 0x61
    or al, 0x03
    out 0x61, al
    ret

; Mute speaker.
speaker_off:
    in al, 0x61
    and al, 0xFC
    out 0x61, al
    ret

; Advance any active beep; called once per BIOS tick from update().
update_sound:
    cmp byte [beep_ticks], 0
    je .done
    dec byte [beep_ticks]
    jnz .done
    ; Current note finished.
    cmp byte [beep_pos], 3
    jae .finish
    inc byte [beep_pos]
    mov byte [beep_ticks], 1
    call speaker_start
    ret
.finish:
    cmp byte [coin_sound_queue], 0
    je .mute
    dec byte [coin_sound_queue]
    jmp play_coin_sound_start
.mute:
    call speaker_off
.done:
    ret

; ----- rendering -----------------------------------------------------------
render:
    call clear_screen
    cmp byte [state], STATE_WIN
    je .win
    cmp byte [state], STATE_LOSE
    je .lose
    call draw_hud
    cmp byte [state], STATE_BEGIN
    je .begin
    call draw_world
    call draw_squeeze_bar
    jmp .ui
.begin:
    call render_begin
    jmp .ui
.win:
    call render_win
    jmp .ui
.lose:
    call render_lose
.ui:
    call draw_seed_ui
    ret

render_begin:
    call make_level_begin
    mov si, level_begin_text
    mov cx, 32
    mov dx, 82
    mov bl, 15
    call draw_big_text
    ret

draw_world:
    xor bx, bx
.bricks:
    cmp bl, [brick_count]
    jae .coins
    mov si, bx
    shl si, 1
    mov cx, [brick_x+si]
    mov dx, [brick_y+si]
    mov si, sprite_brick
    call draw_sprite
    inc bx
    jmp .bricks
.coins:
    xor bx, bx
.coin_loop:
    cmp bl, [coin_count]
    jae .skulls
    cmp byte [coin_active+bx], 0
    je .coin_next
    mov si, bx
    shl si, 1
    mov cx, [coin_x+si]
    mov dx, [coin_y+si]
    xor ax, ax
    mov al, [coin_frame]
    shl ax, 1
    mov si, ax
    mov si, [coin_frames+si]
    call draw_sprite
.coin_next:
    inc bx
    jmp .coin_loop
.skulls:
    xor bx, bx
.skull_loop:
    cmp bl, [skull_count]
    jae .oneup
    mov si, bx
    shl si, 1
    mov cx, [skull_x+si]
    mov dx, [skull_y+si]
    mov si, sprite_skull
    call draw_sprite
    inc bx
    jmp .skull_loop
.oneup:
    cmp byte [level], 3
    je .show
    cmp byte [oneup_debug_mode], 0
    je .player
.show:
    cmp byte [oneup_active], 0
    je .player
    mov cx, [oneup_x]
    mov dx, [oneup_y]
    mov si, sprite_1up
    call draw_sprite
.player:
    cmp byte [invincible], 0
    je .player_visible
    cmp byte [invincible_blink], 2
    jb .player_done
.player_visible:
    mov cx, [player_x]
    mov dx, [player_y]
    cmp byte [player_squeeze_active], 0
    je .normal
    mov si, sprite_lives
    jmp .draw
.normal:
    cmp byte [facing], 0
    je .right
    mov si, sprite_player_flip
    jmp .draw
.right:
    mov si, sprite_player
.draw:
    call draw_sprite
.player_done:
    call draw_debug_overlay
    ret

; ----- debug overlay -------------------------------------------------------
draw_debug_overlay:
    cmp byte [debug], 0
    je .done
    call draw_debug_hitboxes
    call draw_debug_info
.done:
    ret

; Outline the actual collision boxes: player light green, coins light
; yellow, skulls red. Rects outline the same box tests used for collisions.
draw_debug_hitboxes:
    ; Player outline (player_box_size square).
    mov cx, [player_x]
    mov dx, [player_y]
    xor ax, ax
    mov al, [player_box_size]
    mov bp, ax
    mov bl, 10
    call outline_rect
    ; Coin outlines (16x16), active coins only.
    xor bx, bx
.coin_loop:
    cmp bl, [coin_count]
    jae .skulls
    cmp byte [coin_active+bx], 0
    je .coin_next
    mov si, bx
    shl si, 1
    mov cx, [coin_x+si]
    mov dx, [coin_y+si]
    mov ax, 16
    mov bp, 16
    mov bl, 14
    call outline_rect
.coin_next:
    inc bx
    jmp .coin_loop
.skulls:
    xor bx, bx
.skull_loop:
    cmp bl, [skull_count]
    jae .done
    mov si, bx
    shl si, 1
    mov cx, [skull_x+si]
    add cx, SKULL_HITBOX_X_MARGIN
    mov dx, [skull_y+si]
    add dx, SKULL_HITBOX_Y_MARGIN
    mov ax, SKULL_HITBOX_WIDTH
    mov bp, SKULL_HITBOX_HEIGHT
    mov bl, 12
    call outline_rect
    inc bx
    jmp .skull_loop
.done:
    ret

; CX x, DX y, AX width, BP height, BL colour. Draws a 1-pixel outline.
outline_rect:
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push bp
    mov [rect_w], ax
    mov [rect_h], bp
    mov [rect_colour], bl
    mov [rect_x], cx
    mov [rect_y], dx
    test ax, ax
    jz .done
    test bp, bp
    jz .done
    mov ax, BACKBUFFER_SEG
    mov es, ax
    ; Top and bottom edge rows: y and y+h-1.
    mov si, [rect_y]
    mov ax, [rect_y]
    add ax, [rect_h]
    dec ax
    mov [debug_scratch], ax
    call .hline
    mov si, [debug_scratch]
    call .hline
    ; Left and right edge columns between the corners.
    mov di, [rect_y]
    inc di
    mov ax, [rect_y]
    add ax, [rect_h]
    dec ax
    mov [debug_scratch], ax
.vloop:
    cmp di, [debug_scratch]
    jae .done
    call .vpoint
    inc di
    jmp .vloop
.done:
    pop bp
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret
; Draw a horizontal run at row SI over [rect_x .. rect_x+rect_w-1], clipped.
.hline:
    cmp si, 200
    jae .clip
    mov ax, si
    shl ax, 6
    mov bp, ax
    mov ax, si
    shl ax, 8
    add bp, ax
    mov cx, [rect_x]
    mov dx, [rect_x]
    add dx, [rect_w]
.hpixel:
    cmp cx, dx
    jae .clip
    cmp cx, 320
    jae .hnext
    mov ax, bp
    add ax, cx
    mov di, ax
    mov al, [rect_colour]
    mov [es:di], al
.hnext:
    inc cx
    jmp .hpixel
.clip:
    ret
; Draw the two side pixels at row DI.
.vpoint:
    mov ax, di
    shl ax, 6
    mov bp, ax
    mov ax, di
    shl ax, 8
    add bp, ax
    mov cx, [rect_x]
    cmp cx, 320
    jae .right
    mov ax, bp
    add ax, cx
    mov si, ax
    mov al, [rect_colour]
    mov [es:si], al
.right:
    mov cx, [rect_x]
    add cx, [rect_w]
    dec cx
    cmp cx, 320
    jae .vdone
    mov ax, bp
    add ax, cx
    mov si, ax
    mov al, [rect_colour]
    mov [es:si], al
.vdone:
    ret

draw_hud:
    mov cx, 0
    mov dx, 0
    mov ax, 320
    mov bp, 24
    mov bl, 4
    call fill_rect
    mov cx, 18
    mov dx, 4
    mov si, sprite_lives
    call draw_sprite
    mov si, hud_lives_text
    mov cx, 38
    mov dx, 8
    mov bl, 15
    call draw_text
    mov al, [lives]
    add al, '0'
    mov [one_digit], al
    mov si, one_digit
    mov cx, 56
    mov dx, 8
    mov bl, 15
    call draw_text
    call make_level_hud
    mov si, level_hud_text
    mov cx, 108
    mov dx, 8
    mov bl, 14
    call draw_text
    ; Hide attempt text on first BEGIN card and Level 5 (only 1 attempt).
    cmp byte [level], 5
    je .no_attempt
    cmp byte [state], STATE_BEGIN
    jne .show_attempt
    cmp byte [attempt_current], 1
    jne .show_attempt
.no_attempt:
    jmp .after_attempt
.show_attempt:
    call make_attempt_hud
    mov si, attempt_hud_text
    mov cx, 166
    mov dx, 8
    mov bl, 14
    call draw_text
.after_attempt:
    ; Timer stays hidden during the LEVEL n - BEGIN! card so the limit is a
    ; surprise once actual gameplay starts.
    cmp byte [state], STATE_BEGIN
    je .done
    mov cx, 238
    mov dx, 4
    mov si, sprite_clock
    call draw_sprite
    call make_time_text
    mov si, time_text
    mov cx, 260
    mov dx, 8
    mov bl, 15
    call draw_text
.done:
    ret

render_win:
    call draw_wavy_win
    mov si, restart_text
    mov cx, 76
    mov dx, 121
    mov bl, 15
    call draw_text
    mov si, congrats_text
    mov cx, 40
    mov dx, 145
    mov bl, 10
    call draw_text
    ret

render_lose:
    mov si, game_over_text
    mov cx, 88
    mov dx, 72
    mov bl, 12
    call draw_big_text
    mov si, restart_text
    mov cx, 76
    mov dx, 160
    mov bl, 15
    call draw_text
    ret

; Left-bottom details: raw generation seed and 1UP arrival countdown.
draw_debug_info:
    call make_debug_seed_text
    mov si, debug_seed_text
    mov cx, 4
    mov dx, 184
    mov bl, 13
    call draw_text
    ; 1UP spawn timer only appears on Level 3+ (where it actually spawns).
    cmp byte [level], 3
    jb .done
    call make_debug_oneup_text
    mov si, debug_oneup_text
    mov cx, 4
    mov dx, 192
    mov bl, 13
    call draw_text
.done:
    ret

; ----- seed entry dialog ----------------------------------------------------
draw_seed_ui:
    cmp byte [seed_ui_active], 0
    je .done
    mov cx, 24
    mov dx, 68
    mov ax, 272
    mov bp, 72
    mov bl, 8
    call fill_rect
    mov cx, 28
    mov dx, 72
    mov ax, 264
    mov bp, 64
    mov bl, 1
    call fill_rect
    mov si, seed_ui_prompt_text
    mov cx, 64
    mov dx, 80
    mov bl, 15
    call draw_text
    mov si, seed_ui_line_text
    mov cx, 112
    mov dx, 100
    mov bl, 14
    call draw_text
    mov si, seed_ui_hint_text
    mov cx, 64
    mov dx, 120
    mov bl, 15
    call draw_text
    mov al, [seed_ui_cursor]
    cmp al, 4
    jbe .cursor_ok
    mov al, 4
.cursor_ok:
    xor ah, ah
    mov bx, ax
    mov cx, 168
    add cx, bx
    add cx, bx
    add cx, bx
    add cx, bx
    add cx, bx
    add cx, bx
    add cx, bx
    add cx, bx
    mov dx, 112
    mov ax, 6
    mov bp, 2
    mov bl, 15
    call fill_rect
.done:
    ret

open_seed_ui:
    mov byte [seed_ui_active], 1
    mov byte [seed_ui_cursor], 0
    mov ax, [seed]
    mov di, seed_ui_digits
    call store_hex_time4
    ret

process_seed_ui_keys:
    cmp byte [key_enter], 0
    je .check_backspace
    mov byte [key_enter], 0
    call commit_seed_ui
    ret
.check_backspace:
    cmp byte [key_backspace], 0
    je .check_left
    mov byte [key_backspace], 0
    call seed_ui_backspace
    ret
.check_left:
    cmp byte [key_left], 0
    je .check_right
    mov byte [key_left], 0
    call seed_ui_move_left
    ret
.check_right:
    cmp byte [key_right], 0
    je .check_0
    mov byte [key_right], 0
    call seed_ui_move_right
    ret
.check_0:
    cmp byte [key_0], 0
    je .check_1
    mov byte [key_0], 0
    mov al, '0'
    call seed_ui_insert_hex
    ret
.check_1:
    cmp byte [key_1], 0
    je .check_2
    mov byte [key_1], 0
    mov al, '1'
    call seed_ui_insert_hex
    ret
.check_2:
    cmp byte [key_2], 0
    je .check_3
    mov byte [key_2], 0
    mov al, '2'
    call seed_ui_insert_hex
    ret
.check_3:
    cmp byte [key_3], 0
    je .check_4
    mov byte [key_3], 0
    mov al, '3'
    call seed_ui_insert_hex
    ret
.check_4:
    cmp byte [key_4], 0
    je .check_5
    mov byte [key_4], 0
    mov al, '4'
    call seed_ui_insert_hex
    ret
.check_5:
    cmp byte [key_5], 0
    je .check_6
    mov byte [key_5], 0
    mov al, '5'
    call seed_ui_insert_hex
    ret
.check_6:
    cmp byte [key_6], 0
    je .check_7
    mov byte [key_6], 0
    mov al, '6'
    call seed_ui_insert_hex
    ret
.check_7:
    cmp byte [key_7], 0
    je .check_8
    mov byte [key_7], 0
    mov al, '7'
    call seed_ui_insert_hex
    ret
.check_8:
    cmp byte [key_8], 0
    je .check_9
    mov byte [key_8], 0
    mov al, '8'
    call seed_ui_insert_hex
    ret
.check_9:
    cmp byte [key_9], 0
    je .check_a
    mov byte [key_9], 0
    mov al, '9'
    call seed_ui_insert_hex
    ret
.check_a:
    cmp byte [key_a], 0
    je .check_b
    mov byte [key_a], 0
    mov al, 'A'
    call seed_ui_insert_hex
    ret
.check_b:
    cmp byte [key_b], 0
    je .check_c
    mov byte [key_b], 0
    mov al, 'B'
    call seed_ui_insert_hex
    ret
.check_c:
    cmp byte [key_c], 0
    je .check_d
    mov byte [key_c], 0
    mov al, 'C'
    call seed_ui_insert_hex
    ret
.check_d:
    cmp byte [key_d], 0
    je .check_e
    mov byte [key_d], 0
    mov al, 'D'
    call seed_ui_insert_hex
    ret
.check_e:
    cmp byte [key_e], 0
    je .check_f
    mov byte [key_e], 0
    mov al, 'E'
    call seed_ui_insert_hex
    ret
.check_f:
    cmp byte [key_f], 0
    je .done
    mov byte [key_f], 0
    mov al, 'F'
    call seed_ui_insert_hex
.done:
    ret

commit_seed_ui:
    call seed_ui_parse_word
    mov [seed], ax
    mov [rng_seed], ax
    mov byte [seed_ui_active], 0
    call setup_level
    mov byte [state], STATE_BEGIN
    ret

seed_ui_backspace:
    cmp byte [seed_ui_cursor], 0
    je .done
    dec byte [seed_ui_cursor]
    xor bx, bx
    mov bl, [seed_ui_cursor]
    mov byte [seed_ui_digits+bx], '0'
.done:
    ret

seed_ui_move_left:
    cmp byte [seed_ui_cursor], 0
    je .done
    dec byte [seed_ui_cursor]
.done:
    ret

seed_ui_move_right:
    cmp byte [seed_ui_cursor], 4
    jae .done
    inc byte [seed_ui_cursor]
.done:
    ret

seed_ui_insert_hex:
    cmp byte [seed_ui_cursor], 4
    jae .done
    xor bx, bx
    mov bl, [seed_ui_cursor]
    mov [seed_ui_digits+bx], al
    inc byte [seed_ui_cursor]
.done:
    ret

seed_ui_parse_word:
    xor bx, bx
    mov si, seed_ui_digits
    mov cx, 4
.next:
    shl bx, 4
    lodsb
    call hex_char_to_nibble
    or bl, dl
    loop .next
    mov ax, bx
    ret

hex_char_to_nibble:
    cmp al, '0'
    jb .maybe_letter
    cmp al, '9'
    jbe .digit
.maybe_letter:
    and al, 0xDF
    cmp al, 'A'
    jb .zero
    cmp al, 'F'
    ja .zero
    sub al, 'A' - 10
    mov dl, al
    ret
.digit:
    sub al, '0'
    mov dl, al
    ret
.zero:
    xor dl, dl
    ret

make_debug_seed_text:
    mov ax, [seed]
    mov di, debug_seed_digits
    call store_hex_time4
    ret

make_debug_oneup_text:
    push bx
    cmp byte [level], 3
    jb .not_available
    cmp byte [oneup_active], 0
    jne .active

    ; Show a live WAIT state with ceiling-style seconds so the overlay never
    ; appears to hit 00:00 one tick before the 1UP actually spawns.
    mov byte [debug_oneup_text+5], 'W'
    mov byte [debug_oneup_text+6], 'A'
    mov byte [debug_oneup_text+7], 'I'
    mov byte [debug_oneup_text+8], 'T'
    mov byte [debug_oneup_text+9], ' '

    mov ax, [oneup_respawn_ticks]
    add ax, 17
    xor dx, dx
    mov cx, 18
    div cx

    xor dx, dx
    mov cx, 60
    div cx

    push dx
    mov di, debug_oneup_minutes
    call store_decimal2
    pop ax
    mov di, debug_oneup_seconds
    call store_decimal2
    pop bx
    ret

.active:
    ; Once spawned, the object is live. Show that clearly instead of a parked
    ; zero countdown so debug output does not look broken.
    mov byte [debug_oneup_text+5], 'A'
    mov byte [debug_oneup_text+6], 'C'
    mov byte [debug_oneup_text+7], 'T'
    mov byte [debug_oneup_text+8], 'I'
    mov byte [debug_oneup_text+9], 'V'
    mov byte [debug_oneup_text+10], 'E'
    mov byte [debug_oneup_text+11], 0
    pop bx
    ret

.not_available:
    ; Levels 1-2 do not have 1UP spawning.
    mov byte [debug_oneup_text+5], 'O'
    mov byte [debug_oneup_text+6], 'F'
    mov byte [debug_oneup_text+7], 'F'
    mov byte [debug_oneup_text+8], 0
    pop bx
    ret

; AX minutes or seconds, written as two digits at DI.
store_decimal2:
    push bx
    xor dx, dx
    mov bl, 10
    div bl
    add al, '0'
    add ah, '0'
    mov [di], al
    mov [di+1], ah
    pop bx
    ret

; AX value, stored as 4 uppercase hex digits at DS:DI.
store_hex_time4:
    push bx
    push cx
    mov bx, ax
    mov cx, 4
.next:
    rol bx, 4
    mov ax, bx
    and al, 0x0F
    cmp al, 10
    jb .digit
    add al, 'A'-10-'0'
.digit:
    add al, '0'
    mov [di], al
    inc di
    loop .next
    pop cx
    pop bx
    ret

draw_squeeze_bar:
    cmp byte [player_squeeze_active], 0
    jne .active
    cmp word [player_squeeze_cooldown], 0
    je .done
    mov cx, 8
    mov dx, 188
    mov ax, 64
    mov bp, 6
    mov bl, 11
    call fill_rect
    mov ax, [player_squeeze_cooldown]
    mov bx, 64
    mul bx
    mov bx, SQUEEZE_COOLDOWN_TICKS
    div bx
    mov bx, ax
    cmp bx, 0
    je .done
    ; Cooldown: SAME position as green, fill from RIGHT to LEFT (backwards)
    mov cx, 8
    add cx, 64
    sub cx, bx
    mov dx, 188
    mov ax, bx
    mov bp, 6
    mov bl, 8
    call fill_rect
    ret
.active:
    mov cx, 8
    mov dx, 188
    mov ax, 64
    mov bp, 6
    mov bl, 8
    call fill_rect
    mov ax, [player_squeeze_ticks]
    mov bx, 64
    mul bx
    mov bx, SQUEEZE_ACTIVE_TICKS
    div bx
    mov bx, ax
    cmp bx, 0
    je .done
    mov cx, 8
    mov dx, 188
    mov ax, bx
    mov bp, 6
    mov bl, 10
    call fill_rect
.done:
    ret

draw_wavy_win:
    mov si, you_won_text
    mov word [text_x], 104
    mov byte [wave_color], 0
.next:
    lodsb
    test al, al
    jz .done
    mov [temp_char], al
    mov al, [wave_tick]
    add al, [wave_color]
    and al, 15
    xor ah, ah
    mov bx, ax
    mov al, [sine_table+bx]
    cbw
    add ax, 80
    mov dx, ax
    mov cx, [text_x]
    mov al, [wave_color]
    and al, 7
    xor ah, ah
    mov bx, ax
    mov bl, [rainbow+bx]
    mov al, [temp_char]
    call draw_big_char
    add word [text_x], 16
    inc byte [wave_color]
    jmp .next
.done:
    ret

make_level_begin:
    mov al, [level]
    add al, '0'
    mov [level_begin_number], al
    ret
make_level_hud:
    mov al, [level]
    add al, '0'
    mov [level_hud_number], al
    ret
make_attempt_hud:
    mov al, [attempt_current]
    add al, '0'
    mov [attempt_hud_current], al
    mov al, [attempt_total]
    add al, '0'
    mov [attempt_hud_total], al
    ret
make_time_text:
    push ax
    push bx
    xor ax, ax
    mov al, [seconds_left]
    mov bl, 10
    div bl
    add al, '0'
    mov [time_tens], al
    mov al, ah
    add al, '0'
    mov [time_ones], al
    pop bx
    pop ax
    ret

clear_screen:
    mov ax, BACKBUFFER_SEG
    mov es, ax
    xor di, di
    xor ax, ax
    mov cx, 32000
    cld
    rep stosw
    ret

; Draw into conventional RAM, then update only pixels that changed on VGA.
; This avoids repeatedly clearing/repainting static HUD pixels and keeps the
; vertical-retrace write window short even on slower legacy processors.
present_frame:
    call wait_for_vretrace
    push ds
    push es
    push si
    push di
    push cx
    mov ax, BACKBUFFER_SEG
    mov ds, ax
    mov ax, VGA_SEG
    mov es, ax
    xor si, si
    xor di, di
    mov cx, 64000
    cld
.compare:
    lodsb
    cmp al, [es:di]
    je .same
    mov [es:di], al
.same:
    inc di
    loop .compare
    pop cx
    pop di
    pop si
    pop es
    pop ds
    ret

; Input-status bit 3 is the VGA vertical-retrace flag in colour modes.
wait_for_vretrace:
    ; Some CSM/VGA shims do not toggle 3DAh reliably. Timeouts prevent a
    ; permanent black-screen hang while retaining tear reduction on real VGA.
    mov dx, 0x3DA
    mov cx, 0xFFFF
.not_retrace:
    in al, dx
    test al, 0x08
    jz .seek_retrace
    loop .not_retrace
    ret
.seek_retrace:
    mov cx, 0xFFFF
.retrace:
    in al, dx
    test al, 0x08
    jnz .done
    loop .retrace
.done:
    ret

; CX x, DX y, AX width, BP height, BL colour
fill_rect:
    push ax
    push bx
    push cx
    push dx
    push di
    mov [rect_w], ax
    mov [rect_h], bp
    mov [rect_colour], bl
    mov ax, BACKBUFFER_SEG
    mov es, ax
    mov ax, dx
    shl ax, 6
    mov di, ax
    mov ax, dx
    shl ax, 8
    add di, ax
    add di, cx
    mov bp, [rect_h]
.row:
    mov cx, [rect_w]
    mov al, [rect_colour]
    rep stosb
    add di, 320
    sub di, [rect_w]
    dec bp
    jnz .row
    pop di
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; SI points to width,height,pixels. CX x, DX y. FF is transparent.
draw_sprite:
    push ax
    push bx
    push cx
    push dx
    push di
    push bp
    xor ax, ax
    lodsb
    mov [sprite_w], ax
    xor ax, ax
    lodsb
    mov [sprite_h], ax
    mov ax, BACKBUFFER_SEG
    mov es, ax
    mov ax, dx
    shl ax, 6
    mov di, ax
    mov ax, dx
    shl ax, 8
    add di, ax
    add di, cx
    mov bp, [sprite_h]
.row:
    mov cx, [sprite_w]
.pixel:
    lodsb
    cmp al, 0xFF
    je .transparent
    mov [es:di], al
.transparent:
    inc di
    loop .pixel
    add di, 320
    sub di, [sprite_w]
    dec bp
    jnz .row
    pop bp
    pop di
    pop dx
    pop cx
    pop bx
    pop ax
    ret

get_font:
    mov ax, 0x1130
    mov bh, 3
    int 0x10
    mov [font_seg], es
    mov [font_off], bp
    ret

; AL char, CX x, DX y, BL colour. Uses the BIOS 8x8 ROM font.
draw_char:
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push bp
    push ds
    and al, 0x7F
    xor ah, ah
    shl ax, 3
    mov si, [font_off]
    add si, ax
    mov ax, [font_seg]
    mov ds, ax
    mov ax, BACKBUFFER_SEG
    mov es, ax
    mov ax, dx
    shl ax, 6
    mov di, ax
    mov ax, dx
    shl ax, 8
    add di, ax
    add di, cx
    mov bp, 8
.row:
    mov ah, [si]
    inc si
    mov cx, 8
.pixel:
    test ah, 0x80
    jz .skip
    mov [es:di], bl
.skip:
    inc di
    shl ah, 1
    loop .pixel
    add di, 312
    dec bp
    jnz .row
    pop ds
    pop bp
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; AL char, CX x, DX y, BL colour. 16x16 scaled glyph.
draw_big_char:
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push bp
    push ds
    and al, 0x7F
    xor ah, ah
    shl ax, 3
    mov si, [font_off]
    add si, ax
    mov ax, [font_seg]
    mov ds, ax
    mov ax, BACKBUFFER_SEG
    mov es, ax
    mov ax, dx
    shl ax, 6
    mov di, ax
    mov ax, dx
    shl ax, 8
    add di, ax
    add di, cx
    mov bp, 8
.row:
    mov ah, [si]
    inc si
    mov cx, 8
.pixel:
    test ah, 0x80
    jz .skip
    mov [es:di], bl
    mov [es:di+1], bl
    mov [es:di+320], bl
    mov [es:di+321], bl
.skip:
    add di, 2
    shl ah, 1
    loop .pixel
    add di, 624
    dec bp
    jnz .row
    pop ds
    pop bp
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; SI zero-terminated string, CX x, DX y, BL colour.
draw_text:
    mov [text_x], cx
    mov [text_y], dx
.next:
    lodsb
    test al, al
    jz .done
    mov cx, [text_x]
    mov dx, [text_y]
    call draw_char
    add word [text_x], 8
    jmp .next
.done:
    ret

draw_big_text:
    mov [text_x], cx
    mov [text_y], dx
.next:
    lodsb
    test al, al
    jz .done
    mov cx, [text_x]
    mov dx, [text_y]
    call draw_big_char
    add word [text_x], 16
    jmp .next
.done:
    ret

; ----- data ----------------------------------------------------------------
state          db 0
level          db 1
lives          db 3
facing         db 0
coin_count     db 0
brick_count    db 0
skull_count    db 0
attempt_current db 1
attempt_total   db 1
coin_min       db 0
coin_span      db 0
seconds_left   db 0
timer_tick     db 0
coin_tick      db 0
coin_frame     db 0
wave_tick      db 0
wave_color     db 0
hurt_cooldown  db 0
skull_move_tick db 0
coins_left     db 0
key_up         db 0
key_down       db 0
key_left       db 0
key_right      db 0
key_enter      db 0
key_e0         db 0
key_backspace  db 0
enter_latch    db 0
key_space      db 0
key_f1         db 0
key_f2         db 0
key_f3         db 0
key_f4         db 0
key_f5         db 0
key_0          db 0
key_1          db 0
key_2          db 0
key_3          db 0
key_4          db 0
key_5          db 0
key_6          db 0
key_7          db 0
key_8          db 0
key_9          db 0
key_a          db 0
key_b          db 0
key_c          db 0
key_d          db 0
key_e          db 0
key_f          db 0
space_latch    db 0
invincible     db 0
invincible_blink db 0
player_squeeze_active db 0
player_box_size db 32
player_step    db 4
oneup_debug_mode db 0
seed_ui_active db 0
seed_ui_cursor db 0
seed           dw 1
rng_seed       dw 1
last_tick      dw 0
begin_ticks    dw 55
player_x       dw 16
player_y       dw 96
next_x         dw 0
next_y         dw 0
skull_next_x    dw 0
skull_next_y    dw 0
font_seg       dw 0
font_off       dw 0
text_x         dw 0
text_y         dw 0
sprite_w       dw 0
sprite_h       dw 0
rect_w         dw 0
rect_h         dw 0
rect_colour    db 0
rect_x         dw 0
rect_y         dw 0
debug_scratch  dw 0
beep_count1    dw 0
beep_count2    dw 0
beep_count3    dw 0
beep_count4    dw 0
beep_ticks     db 0
beep_pos       db 0
coin_sound_queue db 0
temp_char      db 0
one_digit      db '3',0
time_text      db '0','0',':','1','0',0
time_tens      equ time_text+3
time_ones      equ time_text+4
hud_lives_text db 'x',0
level_hud_text db 'LEVEL ','1',0
level_hud_number equ level_hud_text+6
attempt_hud_text db '(', '1', '-', '3', ')',0
attempt_hud_current equ attempt_hud_text+1
attempt_hud_total equ attempt_hud_text+3
level_begin_text db 'LEVEL ','1',' - BEGIN!',0
level_begin_number equ level_begin_text+6
you_won_text   db 'YOU WON!',0
game_over_text db 'GAME OVER!',0
restart_text   db 'Press ENTER to restart',0
debug_seed_text  db 'SEED: $'
debug_seed_digits db '0000',0
debug_oneup_text  db '1UP: WAIT '
debug_oneup_minutes db '00:'
debug_oneup_seconds db '00',0
seed_ui_prompt_text db 'Teleport to custom seed:',0
seed_ui_line_text db 'Seed: [0000]',0
seed_ui_digits equ seed_ui_line_text+7
seed_ui_hint_text db 'Press ENTER to teleport.',0
debug_boot_failed db 0
debug_label_text db '[DEBUG] ',0
debug_info_text db 'INFO ',0
debug_pass_text db 'PASS ',0
debug_warn_text db 'WARN ',0
debug_error_text db 'ERROR ',0
debug_sprite_start_text db 'sprite loading preflight',0
debug_sprite_ok_text db 'sprite loading complete',0
debug_sprite_fail_text db 'sprite loading failed',0
debug_vga_check_text db 'switching to VGA mode 13h',0
debug_vga_fail_text db 'VGA mode 13h init failed',0
debug_vga_warn_text db 'boot stays in text mode and halts',0
debug_vga_pre_warn_text db 'if VGA init fails, do not start the game',0
graphics_fail_plain_text db 'Video mode 13h init failed',0

sprite_debug_table:
    dw sprite_player, sprite_name_player
    dw sprite_player_flip, sprite_name_player_flip
    dw sprite_skull, sprite_name_skull
    dw sprite_brick, sprite_name_brick
    dw sprite_coin1, sprite_name_coin1
    dw sprite_coin1_flip, sprite_name_coin1_flip
    dw sprite_coin2, sprite_name_coin2
    dw sprite_coin2_flip, sprite_name_coin2_flip
    dw sprite_coin3, sprite_name_coin3
    dw sprite_coin3_flip, sprite_name_coin3_flip
    dw sprite_coin4, sprite_name_coin4
    dw sprite_1up, sprite_name_1up
    dw sprite_lives, sprite_name_lives
    dw sprite_clock, sprite_name_clock
sprite_debug_table_end:

sprite_name_player db 'spr/player.png',0
sprite_name_player_flip db 'spr/player.png',0
sprite_name_skull db 'spr/skull.png',0
sprite_name_brick db 'spr/brick.png',0
sprite_name_coin1 db 'spr/coin.png',0
sprite_name_coin1_flip db 'spr/coin.png',0
sprite_name_coin2 db 'spr/coin2.png',0
sprite_name_coin2_flip db 'spr/coin2.png',0
sprite_name_coin3 db 'spr/coin3.png',0
sprite_name_coin3_flip db 'spr/coin3.png',0
sprite_name_coin4 db 'spr/coin4.png',0
sprite_name_1up db 'spr/1up.png',0
sprite_name_lives db 'spr/hud/lives.png',0
sprite_name_clock db 'spr/hud/clock.png',0

congrats_text  db 'Congrats, Thanks for playing!',0
rainbow        db 12,14,10,11,9,13,15,14
sine_table     db 0,1,3,4,5,4,3,1,0,-1,-3,-4,-5,-4,-3,-1

coin_x      times 16 dw 0
coin_y      times 16 dw 0
coin_active times 16 db 0
candidate_x dw 0
candidate_y dw 0
place_tries db 0

brick_x     times 12 dw 0
brick_y     times 12 dw 0
skull_x     times 2 dw 0
skull_y     times 2 dw 0
oneup_x     dw 0
oneup_y     dw 0
oneup_active db 0
oneup_respawn_ticks dw 0
player_squeeze_ticks dw 0
player_squeeze_cooldown dw 0

coin_frames dw sprite_coin1, sprite_coin2, sprite_coin3, sprite_coin4
            dw sprite_coin3_flip, sprite_coin2_flip, sprite_coin1_flip, sprite_coin2_flip
            dw sprite_coin3_flip, sprite_coin4, sprite_coin3, sprite_coin2

palette_data db 0,0,0, 0,0,42, 0,42,0, 0,42,42
             db 42,0,0, 42,0,42, 42,21,0, 42,42,42
             db 21,21,21, 21,21,63, 21,63,21, 21,63,63
             db 63,21,21, 63,21,63, 63,63,21, 63,63,63


wait_for_boot_debug:
    push ax
    push bx
    mov ah, 0
    int 0x1A
    mov bx, dx
.wait:
    mov ah, 0
    int 0x1A
    sub dx, bx
    cmp dx, 18
    jb .wait
    pop bx
    pop ax
    ret

; ----- debug boot preflight / graphics init ---------------------------------
debug_boot_preflight:
    cmp byte [debug], 0
    je .done

    mov byte [debug_boot_failed], 0
    mov si, debug_label_text
    call tty_print_string
    mov si, debug_info_text
    call tty_print_string
    mov si, debug_sprite_start_text
    call tty_print_line
    mov si, sprite_debug_table
.loop:
    cmp si, sprite_debug_table_end
    jae .finish

    lodsw
    mov bx, ax
    lodsw
    mov di, ax
    push si

    mov si, debug_label_text
    call tty_print_string

    cmp byte [bx], 0
    je .error
    cmp byte [bx + 1], 0
    je .error

    mov si, debug_pass_text
    call tty_print_string
    jmp .print_name
.error:
    mov byte [debug_boot_failed], 1
    mov si, debug_error_text
    call tty_print_string
.print_name:
    mov si, di
    call tty_print_line

    pop si
    jmp .loop

.finish:
    cmp byte [debug_boot_failed], 0
    je .ok

    mov si, debug_label_text
    call tty_print_string
    mov si, debug_warn_text
    call tty_print_string
    mov si, debug_sprite_fail_text
    call tty_print_line
    stc
    ret

.ok:
    mov si, debug_label_text
    call tty_print_string
    mov si, debug_pass_text
    call tty_print_string
    mov si, debug_sprite_ok_text
    call tty_print_line
    clc
    ret

.done:
    clc
    ret

init_graphics_mode:
    cmp byte [debug], 0
    je .switch

    mov si, debug_label_text
    call tty_print_string
    mov si, debug_info_text
    call tty_print_string
    mov si, debug_vga_check_text
    call tty_print_line

    mov si, debug_label_text
    call tty_print_string
    mov si, debug_warn_text
    call tty_print_string
    mov si, debug_vga_pre_warn_text
    call tty_print_line

.switch:
    mov ax, 0x0013
    int 0x10
    mov ax, 0x0F00
    int 0x10
    cmp al, 0x13
    je .ok

    mov ax, 0x0003
    int 0x10

    cmp byte [debug], 0
    je .plain_fail

    mov si, debug_label_text
    call tty_print_string
    mov si, debug_error_text
    call tty_print_string
    mov si, debug_vga_fail_text
    call tty_print_line

    mov si, debug_label_text
    call tty_print_string
    mov si, debug_warn_text
    call tty_print_string
    mov si, debug_vga_warn_text
    call tty_print_line
    jmp .halt

.plain_fail:
    mov si, graphics_fail_plain_text
    call tty_print_line

.halt:
    cli
.hang:
    hlt
    jmp .hang

.ok:
    ret

tty_print_line:
    call tty_print_string
tty_newline:
    push ax
    push bx
    mov ah, 0x0E
    xor bh, bh
    mov bl, 0x0F
    mov al, 13
    int 0x10
    mov al, 10
    int 0x10
    pop bx
    pop ax
    ret

tty_print_string:
    push ax
    push bx
.next:
    lodsb
    test al, al
    jz .done
    mov ah, 0x0E
    xor bh, bh
    mov bl, 0x0F
    int 0x10
    jmp .next
.done:
    pop bx
    pop ax
    ret

set_palette:
    mov dx, 0x3C8
    xor al, al
    out dx, al
    inc dx
    mov si, palette_data
    mov cx, 48
.next:
    lodsb
    out dx, al
    loop .next
    ret

%include "src/sprites.inc"

%if ($-$$) > 16384
    %error "Stage 2 exceeds its 32-sector load area"
%endif
times 16384-($-$$) db 0
