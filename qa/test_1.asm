.65832

.include "test_macros.inc"
.include "registers.inc"

.org 0x4000
start:
  ; Set 65C816 mode.
  clc
  xce

  ; Set 65C832 mode.
  clc
  clv
  xce

  ; Set A to 8-bit.
  sep #0x20

  ; Set X/Y to 32 bit.
  rep #0x10

  lda.b #0x01
  cmp.b #0x01
  CHECK_EQUAL

  ; BIT #imm changes only Z (65C02/65816); N and V keep their values.
  ; (This test used to expect BIT #0xc0 to copy bits 7/6 into N/V.)
  ; Checked both ways: N = V = 1 survive BIT #0x01, and N = V = 0
  ; survive BIT #0xc0.
  sep #0xc0
  bit.b #0x01
  CHECK_NOT_ZERO
  php
  pla
  bit.b #0x80
  CHECK_NOT_ZERO
  bit.b #0x40
  CHECK_NOT_ZERO

  rep #0xc0
  lda.b #0x01
  bit.b #0xc0
  CHECK_ZERO
  php
  pla
  bit.b #0x80
  CHECK_ZERO
  bit.b #0x40
  CHECK_ZERO

loop:
  ;; LED on.
  lda.b #0x01
  sta 0x8008
  jsr delay
  ;; LED off.
  lda.b #0x00
  sta 0x8008
  jsr delay
  jmp loop

delay:
  ldx.l #0x0002_0000
delay_loop:
  dex
  bne delay_loop
  rts

error:
  lda.b #0x01
  sta 0x8008
  pla
  brk

