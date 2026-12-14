; Every feature of the Arma CPU in one short program.
; Each register ends with a known value ("-> Rn = v"). The program ends in
; BR 0 (it jumps to itself forever), so the final values stay on screen.
; expect: hits=3 misses=3

; --- arithmetic and logic (each uses the result just before: forwarding)
MOV R2, 12         ; load a number (XOR + ADDI)  -> R2 = 12 (1100)
MOV R3, 10         ;                             -> R3 = 10 (1010)
ADD R4, R2, R3     ; 12 + 10                     -> R4 = 22
SUB R5, R4, R3     ; 22 - 10 = 12
ADDI R5, -2        ; negative immediate          -> R5 = 10
XOR R6, R2, R3     ; 1100 xor 1010 = 0110        -> R6 = 6
AND R7, R2, R3     ; 1100 and 1010 = 1000        -> R7 = 8
OR R8, R2, R3      ; 1100 or 1010 = 1110         -> R8 = 14
NOT R9, R0         ; not 0                       -> R9 = 65535 (-1)
SHL R10, R3        ; 10 << 1                     -> R10 = 20
SHR R11, R3        ; 10 >> 1                     -> R11 = 5
MOV R12, R11       ; copy a register             -> R12 = 5

; --- memory and data cache (H = hit, M = miss)
MOV R1, 7
ST [R0, 4]         ; M  store: Mem[4] = 7 (write-through, line not loaded)
LD [R0, 4]         ; M  line 0 loaded, R1 = 7
ADD R13, R1, R1    ;    uses R1 right after LD (load-use stall) -> R13 = 14
ADD-ST [4], R3     ; H H  Mem[4] = 7 + 10 = 17 (its LD and ST micro-ops)
LD [R0, 20]        ; M  address 32 is in another cache line, R1 = 0
LD [R0, 4]         ; H                           -> R1 = 17

; --- branches (a taken branch flushes the instructions fetched after it)
MOV R14, 3         ; loop counter
ADDI R15, 5        ; loop body: runs 3 times     -> R15 = 15
ADDI R14, -1       ;                             -> R14 = 0
BNZ R14, -2        ; taken twice, not taken the third time
BZ R14, 2          ; R14 = 0: taken, skips the next instruction
ADDI R15, 100      ; skipped
BR 2               ; always taken, skips the next instruction
ADDI R15, 100      ; skipped
BR 0               ; done: wait here forever
