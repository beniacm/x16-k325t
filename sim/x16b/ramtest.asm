; ramtest.asm -- banked RAM test for sim/x16b mode X16B_RAM (acme 0.97: acme -f plain -o ramtest.bin ramtest.asm;
; the bytes are in tb_x16b.cpp, ramtest[]).  Loaded at $0400 through the bridge (HALT + RAM_WRITE), run by SYS 1024.
; With interrupts off:
;   1  bank 0 ($A000-$BFFF, the KERNAL's) copied to $1000-$2FFF
;   2  banks 0..NB-1: every byte of $A000-$BFFF = ((lo + hi) & $FF) XOR bank
;      (bank b and b+64 differ in bit 6 everywhere: an alias of 64..127 onto 0..63 cannot pass)
;   3  banks NB..255: $A000 / $BF80 read $A0 / $BF (open bus) before and after writing $5A / $C3 there
;   4  banks 0..NB-1 verified (every byte): the writes of step 3 must not have landed anywhere
;   5  bank 0 restored, the RAM bank register restored
; Results ($0700): +0/+1 fitted-byte errors (16 bit), +2 first bad fitted bank, +3 = 1 if any,
;                  +4 unfitted banks failing step 3, +5 the first one, +6 = $A5 when done
!cpu 65c02
NB    = 128
ptr   = $30
ptr2  = $32
bank  = $34
RES   = $0700

* = $0400
start   sei
        lda $00
        pha
        ldx #7
-       stz RES,x
        dex
        bpl -
        ; 1  bank 0 -> $1000-$2FFF
        stz $00
        stz ptr
        stz ptr2
        lda #$A0
        sta ptr+1
        lda #$10
        sta ptr2+1
        ldx #32
        ldy #0
cp1     lda (ptr),y
        sta (ptr2),y
        iny
        bne cp1
        inc ptr+1
        inc ptr2+1
        dex
        bne cp1
        ; 2  pattern into banks 0..NB-1
        stz bank
wb      lda bank
        sta $00
        lda #$A0
        sta ptr+1
wpg     ldy #0
wby     tya
        clc
        adc ptr+1
        eor bank
        sta (ptr),y
        iny
        bne wby
        inc ptr+1
        lda ptr+1
        cmp #$C0
        bne wpg
        inc bank
        lda bank
        cmp #NB
        bne wb
        ; 3  banks NB..255: open bus, writes ignored
        lda #NB
        sta bank
ub      lda bank
        sta $00
        lda $A000
        cmp #$A0
        bne ubad
        lda $BF80
        cmp #$BF
        bne ubad
        lda #$5A
        sta $A000
        lda $A000
        cmp #$A0
        bne ubad
        lda #$C3
        sta $BF80
        lda $BF80
        cmp #$BF
        bne ubad
        bra unext
ubad    inc RES+4
        lda RES+4
        cmp #1
        bne unext
        lda bank
        sta RES+5
unext   inc bank
        bne ub
        ; 4  verify banks 0..NB-1
        stz bank
vb      lda bank
        sta $00
        lda #$A0
        sta ptr+1
vpg     ldy #0
vby     tya
        clc
        adc ptr+1
        eor bank
        cmp (ptr),y
        bne vbad
vnext   iny
        bne vby
        inc ptr+1
        lda ptr+1
        cmp #$C0
        bne vpg
        inc bank
        lda bank
        cmp #NB
        bne vb
        bra rest
vbad    inc RES
        bne +
        inc RES+1
+       lda RES+3
        bne vnext
        inc RES+3
        lda bank
        sta RES+2
        bra vnext
        ; 5  bank 0 back
rest    stz $00
        lda #$10
        sta ptr+1
        lda #$A0
        sta ptr2+1
        ldx #32
        ldy #0
cp2     lda (ptr),y
        sta (ptr2),y
        iny
        bne cp2
        inc ptr+1
        inc ptr2+1
        dex
        bne cp2
        pla
        sta $00
        lda #$A5
        sta RES+6
        cli
        rts
