;;; Textured sector planes. Save clipped columns during the BSP walk.
;;; Draw horizontal spans after collecting the sprite posts. Only write
;;; visible plane pixels to SHR before replaying the column lists.
              .rtmodel version, "1"
              .rtmodel core, "*"
#include "offsets.inc"
#include "viewwin.inc"
#include "wpage.inc"
#include "lists.inc"

              .extern _Dp, W_LumpLength, W_GetLumpByNum, planeOn
              .extern viewx, viewy, viewz, viewsin, viewcos, _g_sectors
              .extern iigs_shrcmapA, iigs_shrcmapB, nukage, BS_CM, CN_LSEC
              .extern FixedMul, FixedMul3216, IIGS_MulLo16, _UDivMod32
              .extern R_WallFrame, R_FreeSkyPatch, COLW, flushReplay
              .public R_PlanePrepare, R_FlushPlanes
              .public R_PlaneCeil, R_PlaneFloor, R_PlaneStart, R_PlaneFinish
              .public R_PlaneLumps

;;; The disk prompt never runs during a BSP walk. Reuse its 16 KB for
;;; eight-byte records growing from both ends. On exhaustion, the caller
;;; emits its normal flat fill. No record can overwrite another.
QUEUE         .equ    MM_BUSY
LIMIT         .equ    0x4000
P_X           .equ    0               ; logical column * 2
P_TOP         .equ    2               ; first logical row
P_END         .equ    3               ; row after the last
P_SEC         .equ    4               ; sector address in _g_sectors' bank
P_LIGHT       .equ    6               ; sector colormap * 32

              .section planerows, noinit
textures:     .space  32 * 4          ; far pointers in sector flat order
screenX:      .space  160 * 2         ; logical to SHR byte, -1 if skipped
sourceX:      .space  160 * 2         ; SHR byte to twice the logical column
screenY:      .space  168 * 2         ; SHR row address, zero if skipped
opened        .equ    MM_PLANE_OPEN   ; first SHR byte of each open span

postStart:    .space  160 * 2         ; first sprite record for each column

              .section planecode, text
;;; The GSFLAT record has N colors and N little-endian lump numbers.
;;; Resolve the addresses after each map load, including 4 MB disk loads.
R_PlaneLumps: pha
              jsl     long:W_LumpLength
              sta     dp:.tiny _Dp
              stz     dp:.tiny (_Dp+2)
              lda     ##3
              sta     dp:.tiny (_Dp+4)
              stz     dp:.tiny (_Dp+6)
              jsl     long:_UDivMod32
              sta     long:flatCount
              pla
              jsl     long:W_GetLumpByNum
              sta     dp:.tiny (_Dp+4)
              stx     dp:.tiny (_Dp+6)
              lda     long:flatCount
              tay
              ldx     ##0
1$:           phy
              phx
              lda     [.tiny (_Dp+4)],y
              jsl     long:W_GetLumpByNum
              txy
              plx
              sta     long:textures,x
              tya
              sta     long:(textures+2),x
              ply
              iny
              iny
              inx
              inx
              inx
              inx
              txa
              lsr     a
              lsr     a
              cmp     long:flatCount
              bcc     1$
              lda     dp:.tiny (_Dp+4)
              sta     dp:.tiny _Dp
              lda     dp:.tiny (_Dp+6)
              sta     dp:.tiny (_Dp+2)
              lda     long:flatCount
              rtl
flatCount:    .word   0

R_PlaneStart: lda     ##0
              sta     long:floorEnd
              lda     ##LIMIT
              sta     long:ceilEnd
              jmp     long:R_WallFrame

;;; D = WPAGE, A8, X = twice the logical column, DBR = record bank.
R_PlaneCeil:  rep     #0x20
              lda     long:ceilEnd
              cmp     long:floorEnd
              beq     queueFull
              sec
              sbc     ##8
              sta     long:ceilEnd
              phx
              tax
              sep     #0x20
              lda     dp:W_CT
              sta     long:(QUEUE+P_TOP),x
              lda     dp:W_CB1
              bra     queued
R_PlaneFloor: rep     #0x20
              lda     long:floorEnd
              cmp     long:ceilEnd
              beq     queueFull
              phx
              tax
              clc
              adc     ##8
              sta     long:floorEnd
              sep     #0x20
              lda     dp:W_FT
              sta     long:(QUEUE+P_TOP),x
              lda     dp:W_FCR
queued:       sta     long:(QUEUE+P_END),x
              rep     #0x20
              lda     1,s
              sta     long:(QUEUE+P_X),x
              lda     long:CN_LSEC
              sta     long:(QUEUE+P_SEC),x
              lda     long:BS_CM
              sta     long:(QUEUE+P_LIGHT),x
              plx
              sep     #0x20
              sec
              rtl
queueFull:    sep     #0x20
              clc
              rtl

;;; The IIgs displays SHR writes as they happen. Keep the last frame's
;;; sprite pixels until their replacements are ready. Save COLW just
;;; before drawMasked appends sprite, weapon and masked wall posts.
R_PlanePrepare:
              jsl     long:R_FreeSkyPatch
              lda     long:planeOn
              sta     long:pending
              beq     2$
              ldx     ##(2 * CONST_VIEWWIDTH - 2)
1$:           lda     long:COLW,x
              sta     long:postStart,x
              dex
              dex
              bpl     1$
2$:           rtl

;;; newPage can replay and recycle the lists while drawMasked is still
;;; producing posts. Finish the planes once, before losing the saved tails.
;;; R_PlaneFinish uses a private direct page, so a mid-frame flush
;;; preserves the suspended producer's scratch registers.
R_FlushPlanes:
              jsl     long:R_PlaneFinish
              jmp     long:flushReplay

;;; One bit per logical pixel, split into 11 bands of 16 rows. The
;;; bitmap keeps disjoint posts separate. A fuzz record needs the
;;; background, so it never hides a plane. We only scan records added
;;; since the end of the BSP walk.
STRIDE        .equ    (2 * CONST_VIEWWIDTH)
MASK          .equ    MM_PLANE_MASK
;;; D = MM_PLANE_DP. Leave $CB-$FE for MA through _Dp+19.
;;; PU+2 is zero, so the word at PU+1 returns just U's high byte.
PU            .equ    0
PV            .equ    4
;;; The unmasked loop reads the steps as immediates. The masked
;;; advance and the smaller views read the same words as data.
KBASE         .equ    0x68
PDU           .equ    (KBASE+addU-kernel+1)
PDV           .equ    (KBASE+addV-kernel+1)
DEST          .equ    (KBASE+fullStore-kernel+1)
spanRow       .equ    14
prevLo        .equ    16
prevHi        .equ    18
interval      .equ    20
field         .equ    22
sector        .equ    24
light         .equ    26
advance       .equ    28
stopAt        .equ    30
cursor        .equ    32
sx            .equ    34
sy            .equ    36
keep          .equ    38
period        .equ    40
phase         .equ    42
top           .equ    44
bottom        .equ    46
newTop        .equ    48
newBottom     .equ    50
right         .equ    52
originU       .equ    54
originV       .equ    56
startX        .equ    58
offsetX       .equ    60
du            .equ    62
dv            .equ    64
u             .equ    66
v             .equ    68
height        .equ    70
hSin          .equ    74
hCos          .equ    78
temp          .equ    82
column        .equ    86
postEnd       .equ    88
firstBits     .equ    90
lastBits      .equ    92
lastWord      .equ    94
maskAddr      .equ    96

;;; Track the outermost opaque columns in each band. Spans outside
;;; them need no bit tests. Inside the bounds always test the exact mask.
buildMask:    ldx     ##20
              lda     ##STRIDE
clearBounds:  sta     abs:.kbank minCol,x
              stz     abs:.kbank maxCol,x
              dex
              dex
              bpl     clearBounds
              lda     ##0
              ldx     ##(STRIDE - 2)
1$:           sta     long:MASK,x
              sta     long:(MASK+1*STRIDE),x
              sta     long:(MASK+2*STRIDE),x
              sta     long:(MASK+3*STRIDE),x
              sta     long:(MASK+4*STRIDE),x
              sta     long:(MASK+5*STRIDE),x
              sta     long:(MASK+6*STRIDE),x
              sta     long:(MASK+7*STRIDE),x
              sta     long:(MASK+8*STRIDE),x
              sta     long:(MASK+9*STRIDE),x
              sta     long:(MASK+10*STRIDE),x
              dex
              dex
              bpl     1$
              ldx     ##(STRIDE - 2)
maskColumn:   lda     long:COLW,x
              cmp     abs:.kbank postStart,x
              beq     maskNext
              sta     dp:postEnd
              stx     dp:column
              lda     abs:.kbank postStart,x
              tax
maskRecord:   lda     long:(RECBASE+R_KIND),x
              and     ##255
              beq     maskTex
              cmp     ##K_TEXC
              beq     maskCont
              cmp     ##K_NEXT
              beq     maskLink
              cmp     ##K_FILL
              beq     maskFill
              lda     ##FUZZ_SIZE           ; fuzz (also the size of K_OVL)
              bra     maskAdvance
maskLink:     lda     long:(RECBASE+R_KIND),x
              and     ##0xff00
              tax
              bra     maskCheck
maskFill:     lda     ##FILL_SIZE
              bra     maskAdvance
maskTex:      jsr     .kbank markPost
              lda     ##TEX_SIZE
              bra     maskAdvance
maskCont:     jsr     .kbank markPost
              lda     ##TEXC_SIZE
maskAdvance:  phx
              clc
              adc     1,s
              tax
              ply
maskCheck:    cpx     dp:postEnd
              bne     maskRecord
              ldx     dp:column
maskNext:     dex
              dex
              bpl     maskColumn
              rts

;;; OR [first,end) into the bitmap. For posts spanning bands the first
;;; and last words are partial, with full words in between.
markPost:     phx
              lda     long:(RECBASE+R_END),x
              and     ##255
              asl     a
              pha
              and     ##30
              tay
              lda     abs:.kbank tailBits,y
              eor     ##0xffff
              sta     dp:lastBits
              pla
              and     ##0x01e0
              lsr     a
              lsr     a
              lsr     a
              lsr     a
              tay
              lda     abs:.kbank band,y
              clc
              adc     dp:column
              sta     dp:lastWord
              lda     long:(RECBASE+R_ROW),x
              and     ##255
              asl     a
              pha
              and     ##30
              tay
              lda     abs:.kbank tailBits,y
              sta     dp:firstBits
              pla
              and     ##0x01e0
              lsr     a
              lsr     a
              lsr     a
              lsr     a
              tay
              lda     abs:.kbank band,y
              clc
              adc     dp:column
              tax
              lda     dp:firstBits
1$:           cpx     dp:lastWord
              bne     2$
              and     dp:lastBits
              beq     4$                    ; end on a band boundary
2$:           ora     long:MASK,x
              sta     long:MASK,x
              lda     dp:column     ; columns arrive right to left
              sta     abs:.kbank minCol,y
              lda     abs:.kbank maxCol,y
              bne     3$
              lda     dp:column
              inc     a                     ; exclusive bound, in doubled X
              inc     a
              sta     abs:.kbank maxCol,y
3$:           cpx     dp:lastWord
              beq     4$
              iny
              iny
              txa
              clc
              adc     ##STRIDE
              tax
              lda     ##0xffff
              bra     1$
4$:           plx
              rts

band:         .word   0,320,640,960,1280,1600,1920,2240,2560,2880,3200
tailBits:     .word   0xffff,0xfffe,0xfffc,0xfff8,0xfff0,0xffe0,0xffc0,0xff80
              .word   0xff00,0xfe00,0xfc00,0xf800,0xf000,0xe000,0xc000,0x8000
rowBit:       .word   1,2,4,8,16,32,64,128,256,512,1024,2048,4096,8192,16384,32768
minCol:       .space  22
maxCol:       .space  22
pending:      .word   0

;;; Keep the mask, row cache and direct page in fast bank 0. The fixed
;;; multiply routines use D-relative registers, so they also work here.
;;; DBR = 5 for the code operands and the view tables.
R_PlaneFinish:
              lda     long:pending
              bne     1$
              rtl
1$:           phd
              lda     ##MM_PLANE_DP
              tcd
              phb
              phk
              plb
              stz     dp:(PU+2)
              ldx     ##((kernelEnd-kernel-1) & 0xfffe)
copyKernel:   lda     abs:.kbank kernel,x
              sta     dp:KBASE,x
              dex
              dex
              bpl     copyKernel
              stz     abs:.kbank pending
              jsr     .kbank buildMask
              jsr     .kbank planeView
              lda     ##0xffff              ; invalid absolute height, each frame
              sta     dp:prevHi
              ldx     ##334
clearRows:    sta     long:ROW_HI,x
              dex
              dex
              bpl     clearRows
              lda     long:(viewx+1)        ; 16.16 -> 6.10, modulo 64
              asl     a
              asl     a
              sta     dp:originU
              lda     long:(viewy+1)
              asl     a
              asl     a
              eor     ##0xffff
              inc     a
              sta     dp:originV
              stz     dp:field
              stz     dp:cursor
              lda     abs:.kbank floorEnd
              sta     dp:stopAt
              lda     ##8
              sta     dp:advance
              jsr     .kbank drawPlanes
              lda     ##OFS_SEC_CEILINGHEIGHT
              sta     dp:field
              lda     ##(LIMIT-8)
              sta     dp:cursor
              lda     abs:.kbank ceilEnd
              sec
              sbc     ##8
              sta     dp:stopAt
              lda     ##0xfff8
              sta     dp:advance
              jsr     .kbank drawPlanes
              plb
              pld
              rtl

;;; Each mode keeps the first K rows/columns of every group of N.
;;; A change of view rebuilds the maps. Dither follows the physical row.
planeView:    lda     long:VW_SIZE
              cmp     abs:.kbank lastSize
              bne     1$
              rts
1$:           sta     abs:.kbank lastSize
              and     ##0x00ff
              asl     a
              asl     a
              tax
              lda     abs:.kbank sizes,x
              and     ##255
              sta     dp:keep
              lda     abs:.kbank (sizes+1),x
              and     ##255
              sta     dp:period
              lda     abs:.kbank (sizes+2),x
              and     ##255
              sta     dp:sx
              lda     abs:.kbank (sizes+3),x
              and     ##255
              ldx     ##160
              jsl     long:IIGS_MulLo16
              clc
              adc     ##0x2000
              sta     dp:sy
              stz     dp:phase
              ldx     ##0
2$:           lda     dp:phase
              cmp     dp:keep
              bcs     3$
              lda     dp:sy
              sta     abs:.kbank screenY,x
              clc
              adc     ##160
              sta     dp:sy
              cpx     ##320
              bcs     4$
              lda     dp:sx
              sta     abs:.kbank screenX,x
              asl     a
              tay
              txa
              sta     abs:.kbank sourceX,y
              inc     dp:sx
              bra     4$
3$:           stz     abs:.kbank screenY,x
              cpx     ##320
              bcs     4$
              lda     ##0xffff
              sta     abs:.kbank screenX,x
4$:           inc     dp:phase
              lda     dp:phase
              cmp     dp:period
              bcc     5$
              stz     dp:phase
5$:           inx
              inx
              cpx     ##336
              bcc     2$
              rts
sizes:        .space  8
              .byte   1,4,60,63
              .byte   1,3,53,56
              .space  4
              .byte   1,2,40,42
              .space  4
              .byte   2,3,26,28
              .byte   3,4,20,21
              .space  4
              .byte   1,1,0,0

;;; Sweep runs of consecutive screen columns of the same sector. Only
;;; open or close rows at the two changing edges of the clipped interval.
drawPlanes:   stz     dp:top
              stz     dp:bottom
              lda     ##0xffff
              sta     dp:right
              stz     dp:interval
nextColumn:   ldx     dp:cursor
              cpx     dp:stopAt
              bne     1$
              jmp     .kbank closeAll
1$:           txa
              clc
              adc     dp:advance
              sta     dp:cursor
              lda     long:(QUEUE+P_X),x
              tay
              lda     abs:.kbank screenX,y
              bmi     nextColumn
              sta     dp:sx
              cmp     dp:right
              bne     2$
              lda     long:(QUEUE+P_SEC),x
              cmp     dp:sector
              beq     3$
2$:           phx
              jsr     .kbank closeAll
              plx
              phx
              jsr     .kbank setPlane
              plx
              lda     dp:sx
              sta     dp:right
              stz     dp:interval
3$:           lda     long:(QUEUE+P_TOP),x   ; both edges unchanged: extend all rows
              cmp     dp:interval
              bne     changedEdges
              inc     dp:right
              bra     nextColumn
changedEdges: sta     dp:interval
              and     ##255
              asl     a
              sta     dp:newTop
              lda     long:(QUEUE+P_END),x
              and     ##255
              asl     a
              sta     dp:newBottom
              ldx     dp:top
4$:           cpx     dp:newTop
              bcs     5$
              cpx     dp:bottom
              bcs     5$
              jsr     .kbank span
              inx
              inx
              bra     4$
5$:           ldx     dp:bottom
6$:           cpx     dp:newBottom
              beq     7$
              bcc     7$
              cpx     dp:top
              beq     7$
              dex
              dex
              jsr     .kbank span
              bra     6$
7$:           lda     dp:right
              ldx     dp:newTop
8$:           cpx     dp:top
              bcs     9$
              cpx     dp:newBottom
              bcs     9$
              sta     long:opened,x
              inx
              inx
              bra     8$
9$:           ldx     dp:newBottom
10$:          cpx     dp:bottom
              bcc     11$
              beq     11$
              cpx     dp:newTop
              beq     11$
              dex
              dex
              sta     long:opened,x
              bra     10$
11$:          inc     dp:right
              lda     dp:newTop
              sta     dp:top
              lda     dp:newBottom
              sta     dp:bottom
              brl     nextColumn

closeAll:     ldx     dp:top
1$:           cpx     dp:bottom
              bcs     2$
              jsr     .kbank span
              inx
              inx
              bra     1$
2$:           stz     dp:top
              stz     dp:bottom
              rts

;;; Load the sector's height relative to the eye, tile and current light.
;;; 0..2 in each GSFLAT table are the animated liquid frames.
setPlane:     lda     long:(QUEUE+P_LIGHT),x
              asl     a
              asl     a
              asl     a
              sta     dp:light
              lda     long:(QUEUE+P_SEC),x
              sta     dp:sector
              sta     dp:.tiny _Dp
              lda     long:(_g_sectors+2)
              sta     dp:.tiny (_Dp+2)
              lda     dp:field
              lsr     a
              clc
              adc     ##OFS_SEC_FLOORPIC
              tay
              lda     [.tiny _Dp],y
              cmp     ##3
              bcs     1$
              lda     long:nukage
1$:           asl     a
              asl     a
              tax
              lda     abs:.kbank textures,x
              sta     abs:.kbank (sample+1)
              sta     dp:(KBASE+fullSample-kernel+1)
              sep     #0x20
              lda     abs:.kbank (textures+2),x
              sta     abs:.kbank (sample+3)
              sta     dp:(KBASE+fullSample-kernel+3)
              rep     #0x20
              ldy     dp:field
              lda     [.tiny _Dp],y
              sec
              sbc     long:viewz
              sta     dp:height
              iny
              iny
              lda     [.tiny _Dp],y
              sbc     long:(viewz+2)
              sta     dp:(height+2)
              bpl     2$
              lda     ##0
              sec
              sbc     dp:height
              sta     dp:height
              lda     ##0
              sbc     dp:(height+2)
              sta     dp:(height+2)
2$:           asl     dp:height
              rol     dp:(height+2)
              lda     dp:(height+2)
              cmp     dp:prevHi
              bne     3$
              lda     dp:height
              cmp     dp:prevLo
              bne     3$
              rts
3$:           lda     dp:(height+2)
              sta     dp:prevHi
              lda     dp:height
              sta     dp:prevLo
              sta     dp:.tiny _Dp
              lda     dp:(height+2)
              sta     dp:.tiny (_Dp+2)
              lda     long:(viewsin+2)
              tax
              lda     long:viewsin
              jsl     long:FixedMul
              sta     dp:hSin
              stx     dp:(hSin+2)
              lda     long:(viewcos+2)
              tax
              lda     long:viewcos
              jsl     long:FixedMul
              sta     dp:hCos
              stx     dp:(hCos+2)
              rts

;;; Cache each row's center and half-column steps by the exact 32-bit
;;; eye-to-plane distance. Both directions use the same absolute height.
;;; Each array holds 168 words in the range reserved in memmap.inc.
ROW_HI        .equ    MM_PLANE_ROWS
ROW_LO        .equ    (ROW_HI + 336)
ROW_DU        .equ    (ROW_LO + 336)
ROW_DV        .equ    (ROW_DU + 336)
ROW_U         .equ    (ROW_DV + 336)
ROW_V         .equ    (ROW_U + 336)

;;; X = twice the logical row. Compute the same rounded 6.10 projection
;;; as the uncached path. No texture, light or clip state lives in the cache.
projectRow:   lda     dp:(height+2)
              cmp     long:ROW_HI,x
              bne     projectMiss
              lda     dp:height
              cmp     long:ROW_LO,x
              bne     projectMiss
              lda     long:ROW_DU,x
              sta     dp:du
              lda     long:ROW_DV,x
              sta     dp:dv
              lda     long:ROW_U,x
              sta     dp:u
              lda     long:ROW_V,x
              sta     dp:v
              rts
projectMiss:  lda     dp:(height+2)
              sta     long:ROW_HI,x
              lda     dp:height
              sta     long:ROW_LO,x
              phx
              txa
              sec
              sbc     ##168
              bpl     1$
              eor     ##0xffff
              dec     a
1$:           tax
              lda     abs:.kbank inverse,x
              sta     dp:.tiny _Dp
              lda     dp:hSin
              ldx     dp:(hSin+2)
              jsr     .kbank halfStep
              sta     dp:du
              lda     dp:hCos
              ldx     dp:(hCos+2)
              jsr     .kbank halfStep
              plx
              sta     dp:dv
              sta     long:ROW_DV,x
              jsr     .kbank times160
              clc
              adc     dp:originU
              sta     dp:u
              sta     long:ROW_U,x
              lda     dp:du
              sta     long:ROW_DU,x
              jsr     .kbank times160
              eor     ##0xffff
              sec
              adc     dp:originV
              sta     dp:v
              sta     long:ROW_V,x
              rts

;;; 160*n = (4*n + n) << 5, modulo the texture period.
times160:     sta     dp:.tiny _Dp
              asl     a
              asl     a
              clc
              adc     dp:.tiny _Dp
              asl     a
              asl     a
              asl     a
              asl     a
              asl     a
              rts

;;; X = 2*y. Pixel centers are (x+.5,y+.5), the horizon is 84.
;;; At forward distance 320*h/abs(2*y-167), half a column is
;;; (du,dv) = 2*h*(sin,cos)/abs(2*y-167). V runs towards -world Y.
;;; At the center column add (160*dv,-160*du) to the view position.
;;; Use 6.10 coordinates so 16-bit addition wraps at 64 texels.
span:         lda     abs:.kbank screenY,x
              bne     1$
              rts
1$:           stx     dp:spanRow
              sta     dp:DEST
              and     ##32                  ; bit 5 toggles on odd screen rows
              beq     2$
              lda     ##.word0 iigs_shrcmapB
              bra     3$
2$:           lda     ##.word0 iigs_shrcmapA
3$:           clc
              adc     dp:light
              sta     dp:(KBASE+fullMap-kernel+1)
              lda     long:opened,x
              asl     a
              ldy     abs:.kbank lastSize
              cpy     ##10
              beq     4$
              tay
              lda     abs:.kbank sourceX,y
4$:           sta     dp:startX
              sec
              sbc     ##161                 ; advance before sampling
              sta     dp:offsetX
              jsr     .kbank projectRow
              lda     dp:startX
              beq     leftEdge
              lda     dp:du
              ldx     dp:offsetX
              jsl     long:IIGS_MulLo16
              clc
              adc     dp:u
              sta     dp:PU
              lda     dp:dv
              ldx     dp:offsetX
              jsl     long:IIGS_MulLo16
              clc
              adc     dp:v
              sta     dp:PV
              bra     haveStart
;;; Many rows begin at the left edge. Avoid four random reads of the
;;; quarter-square tables for (u,v) - 161 * (du,dv).
leftEdge:     lda     dp:du
              jsr     .kbank times160
              clc
              adc     dp:du
              eor     ##0xffff
              sec
              adc     dp:u
              sta     dp:PU
              lda     dp:dv
              jsr     .kbank times160
              clc
              adc     dp:dv
              eor     ##0xffff
              sec
              adc     dp:v
              sta     dp:PV
haveStart:    lda     dp:du
              asl     a
              sta     dp:PDU
              lda     dp:dv
              asl     a
              sta     dp:PDV
              ldx     dp:spanRow
              txa
              and     ##0x01e0
              lsr     a
              lsr     a
              lsr     a
              lsr     a
              tay                           ; two times mask band
              lda     abs:.kbank lastSize
              cmp     ##10
              beq     fullSpan
              jmp     .kbank smallSpan

;;; Y is the SHR byte column at full view. A disjoint span bypasses
;;; the mask. Both paths advance the exact same 6.10 coordinates.
fullSpan:     pea     #0x0501               ; switch to SHR, then restore DBR 5
              lda     dp:right
              sta     dp:(KBASE+fullEnd-kernel+1)
              asl     a
              cmp     abs:.kbank minCol,y
              bcc     clearSpan
              beq     clearSpan
              lda     dp:startX
              cmp     abs:.kbank maxCol,y
              bcs     clearSpan
              jsr     .kbank selectMask
              sta     dp:(KBASE+fullBit-kernel+1)
              lda     dp:maskAddr
              sta     dp:(KBASE+fullMask-kernel+1)
              sep     #0x20
              lda     #(testPost-loopBack-2)
              sta     dp:(KBASE+loopBack-kernel+1)
              rep     #0x20
              lda     dp:startX
              lsr     a
              tay
              plb
              jsl     long:(MM_PLANE_DP+KBASE+testPost-kernel)
              plb
              ldx     dp:spanRow
              rts
clearSpan:    sep     #0x20
              lda     #(kernel-loopBack-2)
              sta     dp:(KBASE+loopBack-kernel+1)
              rep     #0x20
              lda     dp:startX
              lsr     a                     ; even, clear carry for first ADC
              tay
              plb
              jsl     long:(MM_PLANE_DP+KBASE)
              plb
              ldx     dp:spanRow
              rts

;;; Copy this relative-branch loop to the private direct page once per
;;; frame. Patching the texture, light and end column then uses bank 0
;;; stores. Keep the last byte below the multiply scratch at $CB.
kernel:       lda     dp:PU                 ; carry clear from CPY or ASL
addU:         adc     ##0
              sta     dp:PU
              lda     dp:PV
              clc
addV:         adc     ##0
              sta     dp:PV
;;; ((v >> 4) & $FC0) | (u >> 10). Combine the high bytes before
;;; shifting off the last two fractional bits of U.
              lsr     a
              lsr     a
              and     ##0x3f00
              ora     dp:(PU+1)
              lsr     a
              lsr     a
              tax
              lda     ##0                   ; TAX needs the hidden B byte zero
              sep     #0x20
fullSample:   lda     long:0x100000,x
              tax
fullMap:      lda     long:iigs_shrcmapA,x
fullStore:    sta     abs:0,y
              rep     #0x20
fullSkip:     iny
fullEnd:      cpy     ##0
loopBack:     bcc     kernel
              rtl
testPost:     tya
              asl     a
              tax
fullMask:     lda     long:MASK,x
fullBit:      bit     ##0
              beq     kernel
              lda     dp:PU                 ; opaque, advance without sampling
              adc     dp:PDU
              sta     dp:PU
              lda     dp:PV
              clc
              adc     dp:PDV
              sta     dp:PV
              bra     fullSkip
kernelEnd:    .byte   0                     ; padding for the word copy

;;; A reduced view skips logical columns. Both modes share the same
;;; start, increments and exact sprite mask in logical coordinates.
smallSpan:    jsr     .kbank selectMask
              sta     abs:.kbank (testBit+1)
              lda     dp:maskAddr
              sta     abs:.kbank (checkMask+1)
              lda     dp:DEST
              sta     abs:.kbank (paint+1)
              lda     dp:(KBASE+fullMap-kernel+1)
              sta     abs:.kbank (mapColor+1)
              lda     dp:right
              dec     a
              asl     a
              tay
              lda     abs:.kbank sourceX,y
              inc     a
              inc     a
              sta     abs:.kbank (endTest+1)
              ldy     dp:startX
              clc
pixel:        lda     dp:PU
              adc     dp:PDU
              sta     dp:PU
              lda     dp:PV
              clc
              adc     dp:PDV
              sta     dp:PV
              lda     abs:.kbank screenX,y
              bmi     skip
              tyx
checkMask:    lda     long:MASK,x
testBit:      bit     ##0
              bne     skip
              lda     dp:PV
              lsr     a
              lsr     a
              and     ##0x3f00
              ora     dp:(PU+1)
              lsr     a
              lsr     a
              tax
sample:       lda     long:0x100000,x
              and     ##255
              tax
              sep     #0x20
mapColor:     lda     long:iigs_shrcmapA,x
              ldx     abs:.kbank screenX,y
paint:        sta     long:0x012000,x
              rep     #0x20
skip:         iny
              iny
endTest:      cpy     ##0
              bcc     pixel
              ldx     dp:spanRow
              rts

selectMask:   lda     abs:.kbank band,y
              clc
              adc     ##.word0 MASK
              sta     dp:maskAddr
              txa
              and     ##30
              tay
              lda     abs:.kbank rowBit,y
              rts

;;; X:A = 2*h*sin or 2*h*cos in 16.16. Round to the nearest 1/1024.
halfStep:     jsl     long:FixedMul3216
              clc
              adc     ##32
              sta     dp:temp
              txa
              adc     ##0
              sta     dp:(temp+2)
              asl     dp:temp
              rol     dp:(temp+2)
              asl     dp:temp
              rol     dp:(temp+2)
              lda     dp:(temp+1)
              rts
;;; round(65536 / (2*i+1)), i = 0..83. The first entry saturates.
inverse:
              .word   65535, 21845, 13107, 9362, 7282, 5958, 5041
              .word   4369, 3855, 3449, 3121, 2849, 2621, 2427
              .word   2260, 2114, 1986, 1872, 1771, 1680, 1598
              .word   1524, 1456, 1394, 1337, 1285, 1237, 1192
              .word   1150, 1111, 1074, 1040, 1008, 978, 950
              .word   923, 898, 874, 851, 830, 809, 790
              .word   771, 753, 736, 720, 705, 690, 676
              .word   662, 649, 636, 624, 612, 601, 590
              .word   580, 570, 560, 551, 542, 533, 524
              .word   516, 508, 500, 493, 485, 478, 471
              .word   465, 458, 452, 446, 440, 434, 428
              .word   423, 417, 412, 407, 402, 397, 392

floorEnd:     .word   0
ceilEnd:      .word   0
lastSize:     .word   0
