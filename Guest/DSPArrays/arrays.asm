; Array arithmetic on the DSP56001, for Tests/MacXTTests/DSPGuestTests.swift.
; In: 32 filter taps, 256 values x, 256 values y. Out, 256 words each: the products x*y,
; x through the filter, the real and the imaginary parts of the Fourier transform of x+jy
; divided by 256; then the x of largest magnitude and its index.
; NeXT's board has separate X and Y memory from $A000 on.

XY      equ     $A000
DONE    equ     $A100           ; X: products, Y: filtered
FT      equ     $A200           ; X: real, Y: imaginary

        org     p:0
        jmp     begin

        org     p:$40
begin   movep   #1,x:<<$FFE0    ; port B is the host port
        ori     #4,omr          ; the sine table at Y:$100
        nop
again   move    #$20,r0
        move    #XY,r1
        move    #XY,r2
        do      #32,intaps
        jsr     hear
        move    x0,x:(r0)+
        nop
intaps
        do      #256,inx
        jsr     hear
        move    x0,x:(r1)+
        nop
inx
        do      #256,iny
        jsr     hear
        move    x0,y:(r2)+
        nop
iny

; products, rounded
        move    #XY,r1
        move    #DONE,r2
        do      #256,mulend
        move    x:(r1),x0
        move    y:(r1)+,y0
        mpyr    x0,y0,a
        move    a,x:(r2)+
mulend

; filter: the ring in Y:$20 is read from the newest value back
        move    #$20,r0
        move    #$20,r4
        movec   #31,m0
        movec   #31,m4
        clr     a
        rep     #32
        move    a,y:(r4)+
        move    #XY,r1
        move    #DONE,r2
        do      #256,firend
        move    x:(r1)+,y1
        move    y1,y:(r4)
        clr     a       x:(r0)+,x0      y:(r4)-,y0
        rep     #31
        mac     x0,y0,a x:(r0)+,x0      y:(r4)-,y0
        macr    x0,y0,a (r4)+
        move    a,y:(r2)+
firend  movec   #$FFFF,m0
        movec   #$FFFF,m4

; the largest magnitude
        clr     a       #XY,r0
        move    #XY,r1
        do      #256,maxend
        move    x:(r0),x0
        cmpm    x0,a
        tlt     x0,a    r0,r1
        move    (r0)+
maxend  move    a,x:<2
        move    r1,x:<3

; transform: x into bit-reversed order forwards, y backwards
        move    #128,n2
        movec   #0,m2
        move    #XY,r1
        move    #FT,r2
        nop
        do      #256,revx
        move    x:(r1)+,x0
        move    x0,x:(r2)+n2
revx    move    #XY+255,r1
        move    #FT+255,r2
        nop
        do      #256,revy
        move    y:(r1)-,x0
        move    x0,y:(r2)-n2
revy    movec   #$FFFF,m2
        movec   #255,m5
        movec   #255,m6
        move    #>1,x0
        move    x0,x:<0         ; butterflies in a group
        move    #>128,x0
        move    x0,x:<1         ; groups
        ori     #4,mr           ; scale down: every value stored is halved
        nop
        do      #8,stgend
        move    #FT,r0
        move    x:<0,n0
        move    x:<0,n1
        move    x:<1,n5
        move    x:<1,n6
        nop
        lua     (r0)+n0,r1
        do      x:<1,grpend
        move    #$140,r5        ; cosine
        move    #$100,r6        ; sine
        nop
        do      x:<0,bflend
        move    y:(r5)+n5,x1
        move    y:(r6)+n6,x0
        move    x:(r1),y0
        move    y:(r1),y1
        move    x:(r0),a
        mac     x1,y0,a
        macr    x0,y1,a
        move    x:(r0),b
        subl    a,b
        move    a,x:(r0)
        move    b,x:(r1)
        move    y:(r0),a
        mac     x1,y1,a
        macr    -x0,y0,a
        move    y:(r0),b
        subl    a,b
        move    a,y:(r0)+
        move    b,y:(r1)+
bflend  move    (r0)+n0
        move    (r1)+n1
        nop
grpend  move    x:<0,a
        lsl     a       x:<1,b
        lsr     b       a1,x:<0
        move    b1,x:<1
        nop
stgend  andi    #$FB,mr
        nop

        move    #DONE,r0
        jsr     tellx
        move    #DONE,r0
        jsr     telly
        move    #FT,r0
        jsr     tellx
        move    #FT,r0
        jsr     telly
        move    x:<2,x0
        jsr     tell
        move    x:<3,a
        move    #>XY,x0
        sub     x0,a
        move    a1,x0
        jsr     tell
        jmp     again

hear    jclr    #0,x:<<$FFE9,hear
        movep   x:<<$FFEB,x0
        rts
tell    jclr    #1,x:<<$FFE9,tell
        movep   x0,x:<<$FFEB
        rts
tellx   do      #256,telxend
        move    x:(r0)+,x0
        jsr     tell
        nop
telxend rts
telly   do      #256,telyend
        move    y:(r0)+,x0
        jsr     tell
        nop
telyend rts
        end
