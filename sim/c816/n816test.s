; n816test.s -- native-mode test program for the X16-compatible core (x16-k325t, criteria S7 / B2).
; Load: a PRG at $0801 with "10 SYS 2061".  Assemble: cl65 -t none --cpu 65816 -C n816test.cfg -o N816TEST.PRG n816test.s
; On a 65C816: native mode, 16-bit arithmetic, MVN of 256 bytes, extapi16 "test" (C = X + Y), at least two VSYNC
; interrupts taken while in native mode, back to emulation mode, prints PASS (or FAIL and a code).
; On a 65C02: prints NO 65C816 and the carry extapi16 returns (the ROM refuses on a 65C02: C = 1).
        .setcpu "65816"
        .smart -
CHROUT   = $FFD2
RDTIM    = $FFDE
EXTAPI16 = $FEA8
SRC      = $6000
DST      = $6200
ptr      = $22                  ; zero-page pointer (free for user programs: r0..r15 are $02-$21)

        .segment "LOADADDR"
        .word $0801
        .segment "CODE"
        .word stub_end, 10
        .byte $9E, "2061", 0
stub_end:
        .word 0
start:  .a8
        .i8
        lda #0
        sta fcode
        clc
        .byte $E2, $03          ; SEP #$03: on the 65C816 sets C (and Z); on the 65C02 a two-byte NOP
        bcs is816
; ---------------------------------------------------------------- 65C02
        ldx #<msg_c02
        ldy #>msg_c02
        jsr print
        lda #0
        clc
        jsr EXTAPI16            ; the ROM refuses on a 65C02 and returns with C = 1
        lda #0
        rol a
        pha
        ldx #<msg_c
        ldy #>msg_c
        jsr print
        pla
        jsr hexdigit
        lda #13
        jmp CHROUT

; ---------------------------------------------------------------- 65C816
is816:  jsr RDTIM
        sta jif0
        ; fill the source block in emulation mode: SRC[i] = i * 7 + 3
        ldx #0
        lda #3
:       sta SRC,x
        clc
        adc #7
        inx
        bne :-
        clc
        xce                     ; native mode (E = 0), M = X = 1 still
        rep #$30
        .a16
        .i16
        ; 1: sum 1..300 in 16 bits = 45150 ($B05E)
        lda #0
        ldx #300
:       stx tmp16
        clc
        adc tmp16
        dex
        bne :-
        cmp #45150
        beq :+
        ldx #1
        jmp failn
:       ; 2: 16-bit carry: $FFFF + 2 = $0001, C = 1
        lda #$FFFF
        clc
        adc #2
        bcc f2
        cmp #1
        beq :+
f2:     ldx #2
        jmp failn
:       ; 3: $1234 * 3 = $369C by shift and add
        lda #$1234
        sta tmp16
        asl a
        clc
        adc tmp16
        cmp #$369C
        beq :+
        ldx #3
        jmp failn
:       ; 4: MVN 256 bytes SRC -> DST (bank 0 -> bank 0), then compare
        lda #$00FF              ; count - 1
        ldx #SRC
        ldy #DST
        .byte $54, $00, $00     ; MVN dst bank 0, src bank 0
        cpx #SRC + $100
        beq :+
        ldx #4
        jmp failn
:       sep #$20
        .a8
        ldx #0
:       lda SRC,x
        cmp DST,x
        bne f5
        inx
        cpx #$100
        bne :-
        rep #$20
        .a16
        bra :+
f5:     rep #$20
        ldx #5
        jmp failn
:       ; 5: extapi16 test (C = 0): C = X + Y; needs m = 0, DP = 0 (both true), SP in $01xx (true)
        lda #$0000
        ldx #$1234
        ldy #$4321
        jsr EXTAPI16
        rep #$30
        cmp #$5555
        beq :+
        ldx #6
        jmp failn
:       ; 6: stay in native mode until the jiffy clock has advanced by 2 (VSYNC IRQs taken in native mode)
        ldy #0
wloop:  sep #$30                ; KERNAL calls with m = x = 1, DP = 0, SP in $01xx
        .a8
        .i8
        jsr RDTIM
        sec
        sbc jif0
        cmp #2
        bcs wdone
        rep #$30
        .a16
        .i16
        iny
        cpy #60000              ; about 1.5 s at 8 MHz with the call: give up
        bne wloop
        ldx #7
        jmp failn
wdone:  .a8
        .i8
        sec
        xce                     ; back to emulation mode
        ; 7: emulation mode again: XCE moved E into C, the native E = 0 -> C = 0
        bcc :+
        ldx #8
        jmp failn8
:       ldx #<msg_pass
        ldy #>msg_pass
        jsr print
        rts

failn:  .a16
        .i16
        sep #$30
        sec
        xce
failn8: .a8
        .i8
        stx fcode
        ldx #<msg_fail
        ldy #>msg_fail
        jsr print
        lda fcode
        jsr hexdigit
        lda #13
        jmp CHROUT

print:  stx ptr
        sty ptr + 1
        ldy #0
:       lda (ptr),y
        beq :+
        jsr CHROUT
        iny
        bne :-
:       rts
hexdigit:
        and #$0F
        cmp #10
        bcc :+
        adc #6
:       adc #'0'
        jmp CHROUT

msg_c02:  .byte "NO 65C816", 13, 0
msg_c:    .byte "EXTAPI16 C=", 0
msg_pass: .byte "N816TEST PASS", 13, 0
msg_fail: .byte "N816TEST FAIL ", 0
fcode:  .byte 0
jif0:   .byte 0
tmp16:  .word 0
