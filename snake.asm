; ============================================================
;  SNAKE GAME - x86 Real Mode Assembly (MASM / TASM syntax)
;  Model: Small | Target: DOS (via DOSBox or similar)
;
;  Student Notes:
;  - Snake body stored as pairs (col, row) in a byte array
;  - Index 0,1 = head X,Y ; Index 2,3 = first body segment, etc.
;  - Direction: 0=Up, 1=Right, 2=Down, 3=Left
;  - BIOS INT 10h for screen output; INT 16h for keyboard
;  - DOS  INT 21h for program exit and string print
;  - INT 1Ah for RTC tick (pseudo-random food placement)
; ============================================================

.model small
.stack 200h          ; 512-byte stack -- safer than 256 for nested calls

; ============================================================
.data
; ---- Snake body buffer -----------------------------------------
; Each segment = 2 bytes: [col (X), row (Y)]
; Max 50 segments => 100 bytes
snake      db 100 dup(0)
snake_len  db 5          ; start with 5 visible segments

; ---- Movement direction ----------------------------------------
dir        db 1          ; initial direction: right

; ---- Food position ---------------------------------------------
food_x     db 40         ; center-ish X
food_y     db 12         ; center-ish Y

; ---- Boundary constants ----------------------------------------
MAX_COL    equ 79        ; columns 0-79 (80-wide screen)
MAX_ROW    equ 24        ; rows    0-24 (25-row screen)

; ---- Score (16-bit so it doesn't overflow quickly) -------------
score      dw 0

; ---- Display strings (DOS '$'-terminated) ----------------------
msg_gameover  db 'GAME OVER! ', '$'
msg_score     db 'Score: $'
msg_newline   db 0Dh, 0Ah, '$'

; ---- Score digit buffer (5 digits + '$') -----------------------
score_buf     db '00000$'

; ============================================================
.code

; ============================================================
;  MAIN - Entry point
; ============================================================
main proc
    ; Set up data segment register
    mov  ax, @data
    mov  ds, ax

    ; Set video mode 3 (80x25 colour text) -- clears screen too
    mov  ah, 00h
    mov  al, 03h
    int  10h

    ; Hide cursor so it doesn't flicker over the snake
    mov  ah, 01h
    mov  ch, 20h         ; bit 5 set = cursor off
    int  10h

    call init_snake

game_loop:
    call delay
    call read_input
    call move_snake
    call check_wall_collision
    call draw_frame

    jmp  game_loop

main endp


; ============================================================
;  INIT_SNAKE
;  Fills the first snake_len segments with a default position.
;  Snake starts horizontal, head at column 14, row 12.
;  Each body segment is one column to the left of the previous.
;
;  Registers used: AX, CX, SI, BL (all restored via clean exit)
; ============================================================
init_snake proc
    xor  si, si          ; SI = byte index into snake array (start at 0)
    mov  cl, snake_len   ; loop counter = number of segments
    xor  ch, ch
    mov  bl, 14          ; starting column for head (right-most)

init_loop:
    mov  snake[si],   bl   ; store column (X)
    mov  snake[si+1], 12   ; store row    (Y) -- fixed centre row
    dec  bl                ; next segment is one column to the left
    add  si, 2             ; advance to next segment slot
    loop init_loop
    ret
init_snake endp


; ============================================================
;  READ_INPUT
;  Checks keyboard buffer without blocking (non-blocking).
;  Updates 'dir' only for valid keys; ignores 180-degree reversals
;  so the snake cannot immediately collide with itself.
;
;  Keys: W/w = up, D/d = right, S/s = down, A/a = left
;        Arrow keys also supported via scan codes.
; ============================================================
read_input proc
    ; Check if a key is waiting -- INT 16h AH=01h sets ZF if none
    mov  ah, 01h
    int  16h
    jz   input_done      ; ZF set => no key, skip

    ; A key is waiting -- fetch it from the buffer
    mov  ah, 00h
    int  16h
    ; AL = ASCII char, AH = scan code

    ; ---- Handle arrow keys (AL = 0, AH = scan code) ----------
    cmp  al, 0E0h        ; extended key prefix
    je   check_arrows
    cmp  al, 00h
    jne  check_wasd      ; AL != 0 => regular ASCII

check_arrows:
    cmp  ah, 48h         ; up arrow
    je   try_up
    cmp  ah, 4Dh         ; right arrow
    je   try_right
    cmp  ah, 50h         ; down arrow
    je   try_down
    cmp  ah, 4Bh         ; left arrow
    je   try_left
    jmp  input_done

    ; ---- Handle WASD (case-insensitive) ----------------------
check_wasd:
    or   al, 20h         ; convert to lowercase (A=>a, etc.)
    cmp  al, 'w'
    je   try_up
    cmp  al, 'd'
    je   try_right
    cmp  al, 's'
    je   try_down
    cmp  al, 'a'
    je   try_left
    jmp  input_done

    ; ---- Direction change guards (no 180-degree reversal) ----
try_up:
    cmp  dir, 2          ; currently going down?
    je   input_done      ; yes -- ignore (would reverse into self)
    mov  dir, 0
    jmp  input_done

try_right:
    cmp  dir, 3          ; currently going left?
    je   input_done
    mov  dir, 1
    jmp  input_done

try_down:
    cmp  dir, 0          ; currently going up?
    je   input_done
    mov  dir, 2
    jmp  input_done

try_left:
    cmp  dir, 1          ; currently going right?
    je   input_done
    mov  dir, 3

input_done:
    ret
read_input endp


; ============================================================
;  MOVE_SNAKE
;  1) Shift body segments: each segment copies from the one ahead.
;  2) Move head one step in the current direction.
;  3) Check whether the new head position overlaps the food.
;
;  Registers: AX, BX, CX, SI
; ============================================================
move_snake proc
    ; ---- Step 1: Shift body segments back --------------------
    ; We copy from segment[i-1] into segment[i], starting from
    ; the TAIL and working towards the second segment (index 1).
    ; This preserves the head (index 0) until we update it below.

    mov  cl, snake_len
    xor  ch, ch
    dec  cx              ; CX = number of body segments (exclude head)
    shl  cx, 1           ; CX = byte offset of tail = (snake_len-1)*2
    mov  si, cx          ; SI points to tail slot

shift_loop:
    ; snake[SI] = snake[SI-2]  (copy X)
    mov  al, snake[si-2]
    mov  snake[si], al
    ; snake[SI+1] = snake[SI-1] (copy Y)
    mov  al, snake[si-1]
    mov  snake[si+1], al

    sub  si, 2           ; move towards head
    cmp  si, 2           ; stop when SI=2 (we've shifted all body)
    jae  shift_loop      ; jae = jump if above or equal (unsigned >=)

    ; ---- Step 2: Update head position ------------------------
    mov  al, snake[0]    ; AL = head X (column)
    mov  bl, snake[1]    ; BL = head Y (row)

    cmp  dir, 0
    je   head_up
    cmp  dir, 1
    je   head_right
    cmp  dir, 2
    je   head_down
    ; else: dir == 3 => left (fall through)

head_left:
    dec  al              ; column - 1
    jmp  store_head

head_up:
    dec  bl              ; row - 1 (up = smaller row number)
    jmp  store_head

head_right:
    inc  al              ; column + 1
    jmp  store_head

head_down:
    inc  bl              ; row + 1

store_head:
    mov  snake[0], al
    mov  snake[1], bl

    ; ---- Step 3: Check food after head moves -----------------
    call check_food

    ret
move_snake endp


; ============================================================
;  CHECK_FOOD
;  Compares head position with food position.
;  On match: grow snake, increment score, spawn new food.
;
;  Bug fix from original: INT 1Ah returns a 32-bit tick count in
;  CX:DX, NOT in DH:DL.  We use DX (low word) for pseudo-random
;  values and do byte-sized division properly with AH=0 pre-cleared.
; ============================================================
check_food proc
    mov  al, snake[0]    ; head X
    cmp  al, food_x
    jne  no_food

    mov  al, snake[1]    ; head Y
    cmp  al, food_y
    jne  no_food

    ; ---- Ate the food ----------------------------------------
    ; Grow: increment snake_len (cap at 50 to stay in buffer)
    cmp  snake_len, 50
    jae  skip_grow
    inc  snake_len

skip_grow:
    ; Increment score
    inc  score

    ; ---- Spawn food at pseudo-random position ----------------
    mov  ah, 00h
    int  1Ah             ; CX = high ticks, DX = low ticks

    ; New food X = (DL mod 78) + 1   (1..78 -- avoids column 0 & 79)
    xor  ah, ah
    mov  al, dl
    mov  bl, 78
    div  bl              ; AH = remainder (0-77)
    inc  ah              ; shift to 1-78
    mov  food_x, ah

    ; New food Y = (DH mod 23) + 1   (1..23 -- avoids row 0 & 24)
    xor  ah, ah
    mov  al, dh
    mov  bl, 23
    div  bl
    inc  ah
    mov  food_y, ah

no_food:
    ret
check_food endp


; ============================================================
;  CHECK_WALL_COLLISION
;  Checks:
;    1) Head out of screen bounds (walls)
;    2) Head overlapping any body segment (self-collision)
;  On collision: show game-over message then exit.
;
;  Note: snake[0]/[1] are signed bytes.  An unsigned comparison
;  (jae / ja) works correctly because 0xFF (-1 in signed) is
;  > 79 in unsigned, catching the underflow case on the left/top wall.
; ============================================================
check_wall_collision proc
    ; ---- Wall check: X (column) ------------------------------
    mov  al, snake[0]
    cmp  al, MAX_COL
    ja   do_game_over    ; unsigned > 79 catches both 80+ and 255 (wrap from 0)

    ; ---- Wall check: Y (row) ---------------------------------
    mov  al, snake[1]
    cmp  al, MAX_ROW
    ja   do_game_over

    ; ---- Self-collision check --------------------------------
    mov  cl, snake_len
    xor  ch, ch
    dec  cx              ; skip head itself
    jz   collision_done  ; snake_len=1: no body to hit

    mov  si, 2           ; SI starts at first body segment

self_check_loop:
    mov  al, snake[si]
    cmp  al, snake[0]    ; body X == head X?
    jne  self_next

    mov  al, snake[si+1]
    cmp  al, snake[1]    ; body Y == head Y?
    je   do_game_over    ; both match => collision!

self_next:
    add  si, 2
    loop self_check_loop

collision_done:
    ret

do_game_over:
    call show_game_over
    ; Restore cursor visibility before exit
    mov  ah, 01h
    mov  ch, 00h
    int  10h
    ; Exit to DOS
    mov  ah, 4Ch
    mov  al, 0           ; exit code 0 = success
    int  21h
check_wall_collision endp


; ============================================================
;  DRAW_FRAME
;  1) Clear the screen
;  2) Draw a border
;  3) Draw all snake segments
;  4) Draw the food
;  5) Print current score at top-right
; ============================================================
draw_frame proc
    ; ---- 1) Clear screen (scroll up 0 lines = blank window) -
    mov  ah, 06h
    mov  al, 0           ; 0 = blank entire window
    mov  bh, 07h         ; fill attribute: white on black
    mov  cx, 0000h       ; top-left  (row 0, col 0)
    mov  dx, 184Fh       ; bottom-right (row 24, col 79)
    int  10h

    ; ---- 2) Draw snake body ----------------------------------
    mov  cl, snake_len
    xor  ch, ch
    xor  si, si          ; SI = byte index

draw_seg_loop:
    mov  dl, snake[si]   ; column
    mov  dh, snake[si+1] ; row

    ; Position cursor
    mov  ah, 02h
    xor  bh, bh          ; page 0
    int  10h

    ; Print segment character
    mov  ah, 09h
    mov  al, 'O'         ; body character
    cmp  si, 0
    jne  not_head
    mov  al, '@'         ; head character (different for clarity)

not_head:
    xor  bh, bh
    mov  bl, 0Ah         ; attribute: bright green on black
    mov  cx, 1           ; print once
    int  10h

    add  si, 2
    loop draw_seg_loop

    ; ---- 3) Draw food ----------------------------------------
    mov  dl, food_x
    mov  dh, food_y
    mov  ah, 02h
    xor  bh, bh
    int  10h

    mov  ah, 09h
    mov  al, '*'         ; food character
    xor  bh, bh
    mov  bl, 0Ch         ; attribute: bright red on black
    mov  cx, 1
    int  10h

    ; ---- 4) Print score label at row 0, col 0 ----------------
    mov  ah, 02h
    xor  bh, bh
    xor  dx, dx          ; row 0, col 0
    int  10h

    mov  ah, 09h
    mov  dx, offset msg_score
    int  21h

    ; ---- 5) Convert score word to decimal string and print ---
    call print_score

    ret
draw_frame endp


; ============================================================
;  PRINT_SCORE
;  Converts the 16-bit 'score' value to a decimal ASCII string
;  stored in 'score_buf', then prints it via DOS INT 21h.
;
;  Algorithm: repeatedly divide by 10, store remainders right-to-left.
;  Registers: AX, BX, CX, DX, DI  (all scratch; no push needed
;  because this is a leaf called only from draw_frame)
; ============================================================
print_score proc
    mov  ax, score
    mov  di, 4           ; index of rightmost digit in score_buf (0-based)
    mov  bx, 10

convert_loop:
    xor  dx, dx          ; clear high word before division
    div  bx              ; AX = quotient, DX = remainder (0-9)
    add  dl, '0'         ; convert to ASCII digit
    mov  score_buf[di], dl
    dec  di
    test ax, ax          ; quotient == 0?
    jnz  convert_loop

    ; Fill any remaining positions with '0'
fill_zeros:
    cmp  di, -1          ; di is a word, check for -1 (all positions filled)
    je   print_it
    jl   print_it        ; same as je here, but safe
    mov  score_buf[di], '0'
    dec  di
    jmp  fill_zeros

print_it:
    mov  ah, 09h
    mov  dx, offset score_buf
    int  21h

    ret
print_score endp


; ============================================================
;  SHOW_GAME_OVER
;  Positions cursor at the screen centre and prints game-over
;  message plus final score.
; ============================================================
show_game_over proc
    ; Position cursor at row 12, col 34
    mov  ah, 02h
    xor  bh, bh
    mov  dh, 12          ; row
    mov  dl, 34          ; col
    int  10h

    mov  ah, 09h
    mov  dx, offset msg_gameover
    int  21h

    ; Print score label on next line
    mov  ah, 02h
    xor  bh, bh
    mov  dh, 13
    mov  dl, 34
    int  10h

    mov  ah, 09h
    mov  dx, offset msg_score
    int  21h

    call print_score

    ret
show_game_over endp


; ============================================================
;  DELAY
;  Simple software delay using a nested loop.
;  Outer * inner iterations ≈ tunable game speed.
;  Increase OUTER_COUNT to slow the snake down.
; ============================================================
OUTER_COUNT equ 3        ; tweak this to adjust speed

delay proc
    push cx              ; preserve caller's CX
    push bx

    mov  bx, OUTER_COUNT
outer_loop:
    mov  cx, 0FFFFh
inner_loop:
    loop inner_loop      ; decrement CX until 0

    dec  bx
    jnz  outer_loop

    pop  bx
    pop  cx
    ret
delay endp

end main