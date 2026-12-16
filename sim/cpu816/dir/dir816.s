; dir816.s -- directed 65C816 tests for the CPU alone (sim/cpu816/tb_dir816.cpp, x16-k325t).
; Bench port at $00:F000 (writes): 1 IRQ line low, 2 IRQ line high, 3 NMI pulse (low 3 cycles),
; 4 NMI held low, 5 NMI released, 6 IRQ low after 40 cycles, 7 mark (bench prints the step value
; written to $F001 before), $FF end.  A program-side failure writes $E0+n to $F000 (bench: FAIL).
; The bench checks every interrupt entry (vector, VPB, pushed bytes, P / PBR in the handler, the
; return) against its table, in the order the events happen here.
        .p816
        .smart -
PORT    = $F000
STEP    = $F001
        .macro  port v
        .a8
        sep #$20
        lda #v
        sta PORT
        .endmacro
        .macro  step v
        sep #$20
        lda #v
        sta STEP
        .endmacro
        .macro  fail n
        sep #$20
        lda #($E0 + n)
        sta PORT
        .endmacro

        .segment "CODE"
reset:  .a8
        .i8
        ldx #$FF
        txs
        cld
; --- 1: emulation IRQ (D set before: the handler must see D = 0, RTI restores D = 1)
        step 1
        sed
        cli
        lda #1
        sta PORT                ; IRQ low: taken after this instruction
        nop                     ; return address of event 1
        php
        pla
        and #$08
        bne :+
        fail 1
:       cld
        sei
; --- 2: emulation NMI
        step 2
        lda #3
        sta PORT
        nop
        nop
; --- 3: emulation BRK (B = 1 pushed), returns to PC + 2
        step 3
        brk
        .byte $42
        lda $10                 ; BRK handler wrote $5A here
        cmp #$5A
        beq :+
        fail 3
:
; --- 4: emulation COP
        step 4
        cop $11
        nop
; --- 5: IRQ masked by I = 1, then taken at CLI
        step 5
        sei
        lda #1
        sta PORT
        nop
        nop                     ; no interrupt while I = 1
        cli                     ; taken after CLI's successor? (data sheet: after CLI)
        nop
        sei
; --- 6: WAI with I = 1: wakes on IRQ, continues without vectoring
        step 6
        lda #6
        sta PORT
        wai
        lda #2                  ; release IRQ (the bench checks: no vector pull between WAI and here)
        sta PORT
; --- 7: WAI with I = 0: wakes and vectors, returns after WAI
        step 7
        lda #6
        sta PORT
        cli
        wai
        nop
        sei
; --- 8: NMI held low: exactly one NMI
        step 8
        lda #4
        sta PORT
        ldx #20
:       dex
        bne :-
        lda #5
        sta PORT
        ldx #20
:       dex
        bne :-
; --- 9: native mode, mode switches, relocated direct page and stack
        step 9
        clc
        xce                     ; native, M = X = 1 still
        rep #$30
        .a16
        .i16
        lda #$1234              ; 16-bit immediate (3 bytes): A = $1234
        cmp #$1234
        beq :+
        fail 9
:       ldx #$ABCD
        lda #$3000
        tcd                     ; D = $3000
        sep #$20
        .a8
        lda #$AB
        sta $10                 ; -> $00:3010
        rep #$20
        .a16
        lda #$5FFF
        tcs                     ; S = $5FFF
        sep #$20
        .a8
        lda #$C3
        pha                     ; -> $00:5FFF, S = $5FFE
        rep #$20
        .a16
        pea $4000
        pld                     ; D = $4000
        sep #$20
        .a8
        lda #$77
        sta $05                 ; -> $00:4005
        rep #$20
        .a16
        lda #$0000
        tcd
        lda #$02FF
        tcs                     ; S = $02FF for the native interrupt tests
        sep #$20
        .a8
; --- 10..13: native IRQ / NMI / BRK / COP from bank 1 (PBR pushed, PBR = 0 in the handler)
        step 10
        jml $018000             ; b1code (bank 1)
back0:  .a8
        .i16
; --- 14: XCE back to emulation: X high byte cleared, M = X = 1, S high byte $01
        step 14
        rep #$30
        .a16
        .i16
        ldx #$1234
        ldy #$5678
        lda #$0234
        tcs
        sec
        xce                     ; emulation
        .a8
        .i8
        tsx                     ; X = S low = $34
        cpx #$34
        beq :+
        fail 14
:       php
        pla
        and #$30
        cmp #$30
        beq :+
        fail 15
:       ldx #$FF
        txs
; --- 16: REP / SEP in native mode: M = 0 makes LDA # 3 bytes, SEP #$20 back to 2 bytes
        step 16
        clc
        xce
        rep #$20
        .a16
        lda #$BEEF
        sep #$20
        .a8
        xba                     ; A high byte $BE -> low
        cmp #$BE
        beq :+
        fail 16
:       sec
        xce
        lda #$FF
        sta PORT                ; end

; ---------------------------------------------------------------- handlers (bank 0)
irq_e:  .a8                     ; emulation IRQ / BRK (shared vector)
        .i8
        pha
        lda #2
        sta PORT                ; release the IRQ line (no effect for BRK)
        lda 2,s                 ; pushed P
        and #$10
        beq :+
        lda #$5A                ; BRK
        sta $10
:       pla
        rti
nmi_e:  rti
cop_e:  rti
irq_n:  .a8
        sep #$20
        pha
        lda #2
        sta PORT
        pla
        rti
nmi_n:  rti
brk_n:  rti
cop_n:  rti
bad:    fail 31
        bra bad

        .segment "BANK1"        ; $01:8000
b1code: .a8
        .i16
        sep #$20
        lda #1
        sta PORT                ; native IRQ (I = 0 needed)
        cli
        nop                     ; IRQ taken after CLI + 1 instruction at the latest
        nop
        sei
        step 11
        lda #3
        sta PORT                ; native NMI
        nop
        nop
        step 12
        brk
        .byte $01
        step 13
        cop $02
        nop
        jml f:back0

        .segment "VECS"         ; $FFE0
        .word bad, bad
        .word cop_n             ; $FFE4 COP native
        .word brk_n             ; $FFE6 BRK native
        .word bad               ; $FFE8 ABORT native
        .word nmi_n             ; $FFEA NMI native
        .word bad               ; $FFEC
        .word irq_n             ; $FFEE IRQ native
        .word bad, bad
        .word cop_e             ; $FFF4 COP emulation
        .word bad, bad
        .word nmi_e             ; $FFFA NMI emulation
        .word reset             ; $FFFC RESET
        .word irq_e             ; $FFFE IRQ / BRK emulation
