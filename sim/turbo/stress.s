; stress.s -- one pass of the overclock stress (criteria O2): banks 1..127 of banked RAM filled with a sequence
; (xv = xv * 5 + seed, seed = pass + bank), then the sequence recomputed and compared.  Called from BASIC: SYS 36864.
; $0400/$0401 = mismatches (saturating at $FFFF), $0408/$0409 = passes done.  Bank 0 (KERNAL) is not touched;
; $00 restored; I = 1 during the pass.
        .setcpu "65C02"
ptr = $22
        .segment "LOADADDR"
        .word $9000
        .segment "CODE"
        php
        sei
        lda $00
        pha
        lda #1
        sta bank
bl:     lda bank
        sta $00
        clc
        adc $0408
        sta seed
        ; fill
        lda #$A0
        sta ptr + 1
        stz ptr
        lda seed
        sta xv
fp:     ldy #0
fy:     lda xv
        asl a
        asl a
        clc
        adc xv
        adc seed
        sta xv
        sta (ptr),y
        iny
        bne fy
        inc ptr + 1
        lda ptr + 1
        cmp #$C0
        bne fp
        ; verify
        lda #$A0
        sta ptr + 1
        lda seed
        sta xv
vp:     ldy #0
vy:     lda xv
        asl a
        asl a
        clc
        adc xv
        adc seed
        sta xv
        cmp (ptr),y
        beq ok
        inc $0400
        bne ok
        inc $0401
        bne ok
        dec $0401
        dec $0400
ok:     iny
        bne vy
        inc ptr + 1
        lda ptr + 1
        cmp #$C0
        bne vp
        inc bank
        lda bank
        cmp #128
        bne bl
        inc $0408
        bne :+
        inc $0409
:       pla
        sta $00
        plp
        rts
bank:   .byte 0
seed:   .byte 0
xv:      .byte 0
