; Data cache hit / miss counting. Every memory access is marked H (hit) or
; M (miss). The program ends in BR 0 (it jumps to itself forever), so the
; counters keep their final values.
; Line 0 holds words 0..31 of whichever block was loaded last
; (tag 0 = addresses 0..31, tag 1 = addresses 2048..2079).
; expect: hits=13 misses=7
; The 2-way cache keeps tag 0 and tag 1 of set 0 at the same time, so the
; three conflict misses and the ADD-ST load miss (marked C) become hits.
; expect-2way: hits=16 misses=4
; Enhanced_Cache has only 8-word blocks: address 1F is a miss too, but the
; second LD [R2, 0] and the ADD-ST load are hits.
; expect-enhanced: hits=14 misses=6
MOV R1, 1
ST [R0, 0]         ; M  write miss: nothing cached yet (write-through, no allocate)
LD [R0, 0]         ; M  read miss: line 0 <- tag 0
LD [R0, 1]         ; H
ST [R0, 2]         ; H  write hit: cached word updated too
LD [R0, 1F]        ; H  last word of line 0
LD [R0, 20]        ; M  address 32 is in line 1
LD [R0, 21]        ; H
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
SHL R2, R2         ; R2 = 2048: also line 0, but tag 1
LD [R2, 0]         ; M  conflict: line 0 <- tag 1 (2-way: M, set 0 way 1)
LD [R0, 0]         ; M  conflict: line 0 <- tag 0 (2-way: C)
LD [R2, 0]         ; M  conflict: line 0 <- tag 1 (2-way: C)
ADD-ST [3], R1     ; M + H  its LD micro-op misses (line 0 <- tag 0), its ST hits (2-way: C + H)
MOV R3, 8          ; loop: read words 0..7, all in line 0
MOV R4, 0
LD [R4, 0]         ; H x 8
ADD R5, R5, R1
ADDI R4, 1
ADDI R3, -1
BNZ R3, -4
BR 0               ; done: wait here forever
