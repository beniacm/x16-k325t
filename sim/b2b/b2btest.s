; b2btest.s -- VERA register accesses in consecutive bus cycles (x16-k325t; doc/vera_port.md, "Back-to-back accesses").
; Load: a PRG at $0801 with "10 SYS 2061".  Runs on both CPUs: tests 0-2 (8-bit code) always, tests 3-10 (native
; mode, 16-bit loads / stores / INC, i.e. two VERA cycles 125 ns apart) on the 65C816 only.
; Assemble: cl65 -t none --cpu 65816 -C ../c816/n816test.cfg -o B2BTEST.PRG b2btest.s
; Passes: POKE 1264,<low>:POKE 1265,<high> before RUN (0 = 16).
; Results in low RAM, so they can be read without a picture (x16peek 0400 64) :
;   $0400 "B2B"  $0403 CPU (2 = 65C02, 8 = 65C816)  $0404/05 passes done  $0406 0 = running, $A5 = finished
;   $0407 number of tests run  $0408 + 2n  errors of test n (16 bit)  $0420 + 2n  first wrong value: got, expected
; VRAM used: $10000-$1013F.  Layer 0's HSCROLL is restored; CTRL = 0 at the end.
; Values that could reach CTRL ($9F25) on a design with the defect never have bit 7 set (VERA reset).
        .setcpu "65816"
        .smart -
CHROUT  = $FFD2
AL      = $9F20
AM      = $9F21
AH      = $9F22
D0      = $9F23
D1      = $9F24
CT      = $9F25
HSL     = $9F30
HSH     = $9F31
RES     = $0400
NPASS   = $04F0
ptr     = $22
seed    = $24                   ; pass-dependent value
n       = $25                   ; test number * 2
want    = $26                   ; 2 bytes
left    = $28                   ; 2 bytes

        .segment "LOADADDR"
        .word $0801
        .segment "CODE"
        .word stub_end, 10
        .byte $9E, "2061", 0
stub_end:
        .word 0

.macro  test k
        ldx #(k) * 2
        stx n
.endmacro
.macro  expect val              ; A (8 bit) = got
        ldx val
        jsr check
.endmacro
.macro  native
        clc
        xce
        rep #$20
        .a16
.endmacro
.macro  emul
        sep #$30
        .a8
        .i8
        sec
        xce
.endmacro
.macro  setaddr sel, lo, hi     ; port, $1xxxx address, increment 1 (8-bit writes with other cycles between them)
        lda #sel
        sta CT
        lda #lo
        sta AL
        lda #hi
        sta AM
        lda #$11
        sta AH
.endmacro

start:  .a8
        .i8
        ldx #0
        txa
:       sta RES,x
        inx
        cpx #$40
        bne :-
        lda #'B'
        sta RES
        sta RES+2
        lda #'2'
        sta RES+1
        lda NPASS
        sta left
        ora NPASS+1
        bne :+
        lda #16
        sta left
:       lda NPASS+1
        sta left+1
        lda #3
        sta RES+7
        lda #2
        sta RES+3
        clc
        .byte $E2, $03          ; SEP #$03: C = 1 on the 65C816, a NOP on the 65C02
        bcc :+
        lda #8
        sta RES+3
        lda #11
        sta RES+7
:       sei
        lda HSL
        sta save_hs
        lda HSH
        sta save_hs+1
pass:   lda RES+4               ; seed = pass * 29 + 5; delay (pass & 7) * 5 cycles: every CPU / VERA clock phase
        and #7
        tay
        beq :++
:       dey
        bne :-
:       lda seed
        clc
        adc #29
        sta seed
; ---- 0: ADDR_L / M / H, consecutive STA, read back
        test 0
        lda #0
        sta CT
        lda seed
        ldy #$12
        sta AL
        sty AM
        ldy #$11
        sty AH
        lda AL
        expect seed
        lda #$12
        sta want
        lda AM
        expect want
        lda #$11
        sta want
        lda AH
        expect want
; ---- 1: DATA0 / DATA1 alternating STA, read back with alternating LDA, addresses after it
        test 1
        jsr ports
        ldy #64
        lda seed
:       sta D0
        inc a
        sta D1
        inc a
        dey
        bne :-
        jsr verify8
; ---- 2: INC on a data port (increment 0) and on ADDR_L
        test 2
        setaddr 0, $00, $00
        lda #$01
        sta AH
        lda seed
        sta D0
        inc D0
        ldx seed
        inx
        stx want
        lda D0
        expect want
        lda seed
        sta AL
        inc AL
        lda AL
        expect want
        lda RES+3
        cmp #8
        beq :+
        jmp next
; ================================================================ 65C816, native mode, 16-bit accumulator
; ---- 3: 16-bit store to ADDR_L / M
:       test 3
        lda #0
        sta CT
        lda seed
        sta want
        eor #$5A
        sta want+1
        native
        lda want
        sta AL
        emul
        lda AL
        expect want
        lda AM
        expect want+1
; ---- 4: 16-bit stores to DATA0 / DATA1, checked with 8-bit reads
        test 4
        jsr ports
        ldy #64
        native
        lda seed                ; low byte = seed, high byte = seed + 1
        and #$00FF
        sta want
        xba
        ora want
        clc
        adc #$0100
:       sta D0
        sep #$20
        .a8
        clc
        adc #2                  ; 8-bit add: the high byte (B) follows below
        xba
        clc
        adc #2
        xba
        rep #$20
        .a16
        dey
        bne :-
        emul
        jsr verify8
; ---- 5: 16-bit loads from DATA0 / DATA1 (contents written with 8-bit stores), addresses after it
        test 5
        jsr ports
        ldy #64
        lda seed
:       sta D0
        inc a
        sta D1
        inc a
        dey
        bne :-
        jsr ports
        lda seed
        sta want
        inc a
        sta want+1
        ldy #64
t5:     native
        lda D0
        sta got
        emul
        lda got
        expect want
        lda got+1
        expect want+1
        inc want
        inc want
        inc want+1
        inc want+1
        dey
        bne t5
        jsr endaddr
; ---- 6: 16-bit store to a register pair (layer 0 HSCROLL, 12 bits)
        test 6
        lda seed
        sta want
        lsr a
        lsr a
        lsr a
        lsr a
        eor #$0A
        sta want+1
        native
        lda want
        sta HSL
        emul
        lda HSL
        expect want
        lda HSH
        expect want+1
; ---- 7: 16-bit INC of ADDR_L / M (reads low, high; writes high, low): $xxFF + 1
        test 7
        lda #0
        sta CT
        lda #$FF
        sta AL
        lda seed
        sta AM
        native
        inc AL
        emul
        stz want
        lda AL
        expect want
        ldx seed
        inx
        stx want
        lda AM
        expect want
; ---- 8: 16-bit store to DATA1 / CTRL
        test 8
        jsr ports
        lda #$55
        sta D1
        jsr ports
        lda #1
        sta CT
        lda seed
        and #$7E
        sta want
        stz want+1
        native
        lda want
        sta D1
        emul
        lda CT
        expect want+1
        lda #0
        sta CT
        jsr ports
        lda D1
        expect want
; ---- 9: 16-bit store to ADDR_H / DATA0
        test 9
        setaddr 0, $00, $00
        lda #$AA
        sta D0
        setaddr 0, $00, $00
        lda #0                  ; bank 0, increment 0: the store below must set bank 1 before its data byte
        sta AH
        lda #$11
        sta want
        lda seed
        ora #1                  ; (never $AA)
        sta want+1
        native
        lda want
        sta AH
        emul
        lda AH
        expect want
        lda AL
        ldx #1
        jsr check
        setaddr 0, $00, $00
        lda D0
        expect want+1
; ---- 10: 16-bit load from ADDR_H / DATA0: DATA0 steps once
        test 10
        setaddr 0, $00, $00
        native
        lda AH
        emul
        lda AL
        ldx #1
        jsr check

next:   inc RES+4
        bne :+
        inc RES+5
:       lda left
        bne :+
        dec left+1
:       dec left
        lda left
        ora left+1
        beq :+
        jmp pass
:       lda save_hs
        sta HSL
        lda save_hs+1
        sta HSH
        lda #0
        sta CT
        lda #$A5
        sta RES+6
        cli
; ---- report on the screen: PASS or FAIL
        lda #0
        ldx #21
:       ora RES+8,x
        dex
        bpl :-
        tax
        beq :+
        ldx #<msg_fail
        ldy #>msg_fail
        bra print
:       ldx #<msg_pass
        ldy #>msg_pass
print:  stx ptr
        sty ptr+1
        ldy #0
:       lda (ptr),y
        beq :+
        jsr CHROUT
        iny
        bne :-
:       rts

; both ports to their areas ($10000, $10100), increment 1, CTRL = 0
ports:  setaddr 1, $00, $01
        setaddr 0, $00, $00
        rts
; 64 + 64 bytes: seed, seed + 1, seed + 2 ... alternating between the ports; then the end addresses
verify8:
        jsr endaddr
        jsr ports
        lda seed
        sta want
        ldy #64
:       lda D0
        expect want
        inc want
        lda D1
        expect want
        inc want
        dey
        bne :-
endaddr:                        ; each port has made 64 steps
        lda #1
        sta CT
        lda AL
        ldx #64
        jsr check
        lda AM
        ldx #1
        jsr check
        lda #0
        sta CT
        lda AL
        ldx #64
        jsr check
        lda AM
        ldx #0
; A = got, X = expected; counts in test n, keeps the first wrong pair; Y kept
check:  sta cg
        stx cw
        cmp cw
        bne :+
        rts
:       ldx n
        lda RES+8,x
        ora RES+9,x
        bne :+
        lda cg
        sta RES+$20,x
        lda cw
        sta RES+$21,x
:       inc RES+8,x
        bne :+
        inc RES+9,x
        bne :+
        dec RES+8,x             ; stay at $FFFF
        dec RES+9,x
:       rts

msg_pass: .byte "B2BTEST PASS", 13, 0
msg_fail: .byte "B2BTEST FAIL", 13, 0
save_hs: .word 0
got:    .word 0
cg:     .byte 0
cw:     .byte 0
