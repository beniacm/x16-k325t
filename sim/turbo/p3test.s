; p3test.s -- criteria P3 (x16-k325t turbo): banked RAM banks 0..127, every byte with a pattern of its own
; (bank + address high + address low, XOR $5A), written then read back; then a 32-bit sum of all 16 ROM banks
; ($C000-$FFFF each).  Results: $0400/$0401 error count (low/high, saturating), $0402 first failing bank,
; $0404-$0407 ROM sum (little endian).  Bank 0 (KERNAL variables) is saved to $3000-$4FFF
; before and restored after.  Mark $9EF0 = $21 at start, $22 at the end.  I = 1 throughout; bank
; registers restored at the end.
        .setcpu "65C02"
ptr  = $22
        .segment "LOADADDR"
        .word $0801
        .segment "CODE"
        .word stub_end, 10
        .byte $9E, "2061", 0
stub_end: .word 0
        sei
        lda $00
        pha
        lda $01
        pha
        lda #$21
        sta $9EF0
        stz $0400
        stz $0401
        lda #$FF
        sta $0402
; ---- save bank 0 (KERNAL variables) to $3000-$4FFF
        stz $00
        jsr copy0
; ---- write all banks
        stz bank
@wb:    lda bank
        sta $00
        lda #$A0
        sta ptr + 1
        stz ptr
@wp:    ldy #0
@wy:    tya
        clc
        adc ptr + 1
        adc bank
        eor #$5A
        sta (ptr),y
        iny
        bne @wy
        inc ptr + 1
        lda ptr + 1
        cmp #$C0
        bne @wp
        inc bank
        lda bank
        cmp #128
        bne @wb
; ---- read back
        stz bank
@rb:    lda bank
        sta $00
        lda #$A0
        sta ptr + 1
@rp:    ldy #0
@ry:    tya
        clc
        adc ptr + 1
        adc bank
        eor #$5A
        cmp (ptr),y
        beq @ok
        jsr bad
@ok:    iny
        bne @ry
        inc ptr + 1
        lda ptr + 1
        cmp #$C0
        bne @rp
        inc bank
        lda bank
        cmp #128
        bne @rb
; ---- ROM sum
        stz $0404
        stz $0405
        stz $0406
        stz $0407
        stz bank
@ob:    lda bank
        sta $01
        lda #$C0
        sta ptr + 1
        stz ptr
@op:    ldy #0
@oy:    lda (ptr),y
        clc
        adc $0404
        sta $0404
        bcc :+
        inc $0405
        bne :+
        inc $0406
        bne :+
        inc $0407
:       iny
        bne @oy
        inc ptr + 1
        bne @op                 ; up to $FFFF
        inc bank
        lda bank
        cmp #16
        bne @ob
        stz $00                 ; restore bank 0
        jsr copyback
        pla
        sta $01
        pla
        sta $00
        lda #$22
        sta $9EF0
        cli
        rts
bad:    lda $0402
        cmp #$FF
        bne :+
        lda bank
        sta $0402
:       inc $0400
        bne :+
        inc $0401
        bne :+
        dec $0401
:       rts
copy0:  ldx #0                   ; $A000-$BFFF of the selected bank -> $3000-$4FFF
cl1:     lda $A000,x
src = * - 2
        sta $3000,x
dst = * - 2
        inx
        bne cl1
        inc src + 1
        inc dst + 1
        lda src + 1
        cmp #$C0
        bne cl1
        lda #$A0
        sta src + 1
        lda #$30
        sta dst + 1
        rts
copyback: ldx #0
cl2:     lda $3000,x
src2 = * - 2
        sta $A000,x
dst2 = * - 2
        inx
        bne cl2
        inc src2 + 1
        inc dst2 + 1
        lda dst2 + 1
        cmp #$C0
        bne cl2
        rts
bank:   .byte 0
