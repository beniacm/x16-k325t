; turbotest.s -- criteria T2 (x16-k325t turbo): measurements in simulated real time.  The bench
; (sim/sys/tb_sys.cpp: SYS_MARK_ADDR, SYS_IRQLOG, SYS_YMLOG and the strobe counters) timestamps the marks
; written to $9EF0 and the edges of the IRQ line / the YM's busy flag.  65C02 code (runs on both CPUs).
;   marks 1/2   CPU-bound loop (I = 1, memory only)
;   marks 3/4   VIA1 timer 1 free-running, latch 40000: 5 IRQ edges (period must be 40002 x 125 ns)
;   marks 5/6   YM2151 timer A (NA = 512): 4 IRQ edges; every YM write waits for the busy flag first
;   marks 7/8   VERA DATA0: 256 writes ($10000.., increment 1), address reset, 256 reads + compare
; Results: $0400 = VERA compare errors, $0401 = VERA ADDR_L/M after the reads (expect $00 / $01 -> 0, 1).
        .setcpu "65C02"
MARK    = $9EF0
VERA_AL = $9F20
VERA_AM = $9F21
VERA_AH = $9F22
VERA_D0 = $9F23
VERA_CT = $9F25
VERA_IE = $9F26
VIA_T1L = $9F04
VIA_T1H = $9F05
VIA_ACR = $9F0B
VIA_IFR = $9F0D
VIA_IER = $9F0E
YM_A    = $9F40
YM_D    = $9F41

        .segment "LOADADDR"
        .word $0801
        .segment "CODE"
        .word stub_end, 10
        .byte $9E, "2061", 0
stub_end:
        .word 0
start:  sei
        lda VERA_IE
        sta save_ie
        stz VERA_IE             ; no VERA IRQs during the test
        lda VIA_ACR
        sta save_acr
        lda VIA_IER
        sta save_ier
        lda #$7F
        sta VIA_IER
; ---- 1: CPU-bound loop
        lda #1
        sta MARK
        ldy #0
        ldx #0
:       dex
        bne :-
        dey
        bne :-
        lda #2
        sta MARK
; ---- 2: VIA1 timer 1, free-running, IRQ enabled (the CPU does not take it: I = 1)
        lda #3
        sta MARK
        lda #$40
        sta VIA_ACR             ; T1 continuous
        lda #$C0
        sta VIA_IER             ; T1 IRQ on
        lda #<40000
        sta VIA_T1L
        lda #>40000
        sta VIA_T1H             ; start
        ldx #5
@v1:    bit VIA_IFR
        bvc @v1
        lda VIA_T1L             ; T1CL read clears the flag (IRQ line released)
        dex
        bne @v1
        lda #$40
        sta VIA_IER             ; T1 IRQ off
        lda save_acr
        sta VIA_ACR
        lda #4
        sta MARK
; ---- 3: YM timer A
        lda #5
        sta MARK
        ldx #$10
        lda #$80                ; NA = 512: CLKA1 = NA >> 2
        jsr ymw
        ldx #$11
        lda #$00
        jsr ymw
        ldx #$14
        lda #$15                ; load A, IRQ enable A, reset flag A
        jsr ymw
        ldy #4
@y1:    lda YM_D
        and #$01
        beq @y1
        ldx #$14
        lda #$15                ; reset flag A (IRQ released), keep running
        jsr ymw
        dey
        bne @y1
        ldx #$14
        lda #$30                ; stop A and B, reset both flags, IRQs off
        jsr ymw
        lda #6
        sta MARK
; ---- 4: VERA DATA0
        lda #7
        sta MARK
        stz VERA_CT
        stz VERA_AL
        stz VERA_AM
        lda #$11                ; increment 1, bank 1 ($10000)
        sta VERA_AH
        ldx #0
        lda #1
@w1:    sta VERA_D0
        clc
        adc #3
        inx
        bne @w1
        stz VERA_AL
        stz VERA_AM
        lda #$11
        sta VERA_AH
        stz errs
        ldx #0
        lda #1
        sta expect
@r1:    lda VERA_D0
        cmp expect
        beq :+
        inc errs
:       lda expect
        clc
        adc #3
        sta expect
        inx
        bne @r1
        lda errs
        sta $0400
        lda VERA_AL
        sta $0401
        lda VERA_AM
        sta $0402
        lda #8
        sta MARK
; ---- restore
        lda save_ier
        ora #$80
        sta VIA_IER
        lda save_ie
        sta VERA_IE
        cli
        rts

ymw:    bit YM_D                ; wait while busy
        bmi ymw
        stx YM_A
        bit YM_D                ; address -> data: at least 10 cycles at 8 MHz (Programmer's Reference); three
        bit YM_D                ; status reads are slow I/O accesses (4 x 125 ns each at every CPU speed)
        bit YM_D
        sta YM_D
        rts

save_ie:  .byte 0
save_acr: .byte 0
save_ier: .byte 0
errs:     .byte 0
expect:   .byte 0
