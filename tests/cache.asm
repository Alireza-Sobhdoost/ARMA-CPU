; Data cache: direct-mapped, address = [tag 9][line 6][word 5], 32 words per
; line, write-through. Addresses 2048 apart use the same cache line with a
; different tag, so they keep replacing each other (conflict misses).
MOV R2, 1
SHL R2, R2
SHL R2, R2
SHL R2, R2
SHL R2, R2
SHL R2, R2
SHL R2, R2
SHL R2, R2
SHL R2, R2
SHL R2, R2
SHL R2, R2
SHL R2, R2         ; R2 = 2048
MOV R1, 11
ST [R0, 5]         ; store miss: memory only (no write-allocate)
LD [R0, 5]         ; read miss: line 0 loaded, R1 = 11
LD [R0, 6]         ; hit (same line), R1 = 0
MOV R1, 22
ST [R2, 5]         ; Mem[2053] = 22: same cache line as address 5
LD [R2, 5]         ; miss: line 0 now holds 2048..2079, R1 = 22
LD [R0, 5]         ; conflict miss, R1 = 11
MOV R1, 33
ST [R0, 5]         ; store hit: cache and memory both updated
LD [R0, 5]         ; hit, must be 33 (not the old 11)
LD [R2, 5]         ; conflict miss, R1 = 22
LD [R0, 5]         ; miss: 33 must come from memory (write-through)
ADD-ST [5], R1     ; Mem[5] = 33 + 33 = 66 (its LD misses, its ST hits)
LD [R0, 5]         ; R1 = 66
MOV R1, 7
ST [R0, 1F]        ; last word of line 0
MOV R1, 8
ST [R0, 20]        ; first word of line 1
LD [R0, 1F]        ; R1 = 7
LD [R0, 20]        ; R1 = 8
ADD R3, R1, R1     ; load-use right after a miss, R3 = 16
MOV R1, 44
ST [R0, 80]        ; offset -128: address 65408, near the top of the 16-bit range
LD [R0, 80]        ; miss, R1 = 44
ADD R4, R3, R3     ; R4 = 32, in WB while the next LD waits for memory
LD [R2, 6]         ; miss
ADD R5, R4, R4     ; needs R4 from WB forwarding while frozen, R5 = 64
MOV R9, 72
ADD R9, R9, R9     ; R9 = 144 = 0x90
MOV R1, 5
ADD-ST [90], R1    ; ADDR is unsigned: Mem[144] = 5 (not Mem[65424])
ADD-ST [90], R1    ; Mem[144] = 10
LD [R9, 0]         ; R1 = 10
MOV R6, 4          ; loop: R8 = Mem[4] + ... + Mem[7] = 66 (mostly hits)
MOV R7, 4
LD [R7, 0]         ; loop body
ADD R8, R8, R1
ADDI R7, 1
ADDI R6, -1
BNZ R6, -4
