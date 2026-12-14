; expect: hits=5 misses=2
MOV R1, 5          ; R1 = 5
ST [R0, 3]         ; M    Mem[3] = 5 (store miss: line not loaded)
ADD-ST [3], R1     ; M H  Mem[3] = 5 + 5 = 10
LD [R0, 3]         ; H    R1 = 10
ADD R2, R1, R1     ;      load-use stall, then forwarding: R2 = 20
BZ R0, 2           ;      taken: the next instruction is flushed
ADDI R2, 100       ;      skipped
ADD-ST [3], R2     ; H H  Mem[3] = 10 + 20 = 30
LD [R0, 3]         ; H    R1 = 30
BR 0               ;      done