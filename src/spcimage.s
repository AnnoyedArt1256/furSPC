.setcpu "none"
.include "spc-65c02.inc"
.include "features.inc"

.define NOTE_MAX NOTE_BASE+95

.define loop_pattern_num 0
.define porta_once 1
.define SLIDE_SPEED 0

.if LINEAR_PITCH
  .define PORT_STEPS PITCH_SLIDE_SPEED-1
.else
  .define PORT_STEPS SLIDE_SPEED+1
.endif

; 0: legacy method
; 1: non-legacy (MORE ACCURATE) method (still non-linear though)
.define SLIDE_METHOD 1

.define chnum 8

.macro decx addr
 pha
 lda addr, x
 dec a
 sta addr, x 
 pla
.endmacro

.macro incx addr
 pha
 lda addr, x
 inc a
 sta addr, x 
 pla
.endmacro

.macro ldya addr
.local addr1
addr1 = addr
 lda (<addr), y
.endmacro


.macro stya addr
.local addr1
addr1 = addr
  .assert addr <= $00FE, error, "stya works only in zero page"
  movw <addr, ya
.endmacro

; MMIO at $00F0-$00FF
TIMEREN     := $00F1  ; 0-2: enable timer; 7: enable ROM in $FFC0-$FFFF
DSPADDR     := $00F2
DSPDATA     := $00F3
TIMERPERIOD := $00FA  ; Divisors for timers (0, 1: 8 kHz base; 2: 64 kHz base)
TIMERVAL    := $00FD  ; Number of times timer incremented (bits 3-0; cleared on read)

DSP_CLVOL    = $00
DSP_CRVOL    = $01
DSP_CFREQLO  = $02  ; Playback frequency in 7.8125 Hz units
DSP_CFREQHI  = $03  ; (ignored 
DSP_CSAMPNUM = $04  
DSP_CATTACK  = $05  ; 7: set; 6-4: decay rate; 3-0: attack rate
DSP_CSUSTAIN = $06  ; 7-5: sustain level; 4-0: sustain decay rate
DSP_CGAIN    = $07  ; Used only when attack is disabled

DSP_LVOL     = $0C
DSP_ECHOFB = $0D
DSP_RVOL     = $1C
DSP_LECHOVOL = $2C
DSP_RECHOVOL = $3C
DSP_KEYON    = $4C
DSP_KEYOFF   = $5C
DSP_FLAGS    = $6C  ; 5: disable echo; 4-0: set LFSR rate
DSP_FMCH     = $2D  ; Modulate these channels' frequency by the amplitude before it
DSP_NOISECH  = $3D  ; Replace these channels with LFSR noise
DSP_ECHOCH   = $4D  ; Echo comes from these channels
DSP_SAMPDIR  = $5D  ; High byte of base address of sample table
DSP_ECHOSTRT = $6D
DSP_ECHODEL  = $7D

.export sample_dir, spc_entry

.segment "SPCZEROPAGE"
kon_mirror: .res 1
koff_mirror: .res 1
.if SNES_ENV_REL || SNES_ENV_DEC || SNES_ENV_EXP
rel_pending: .res 1
rel_gain: .res 1
.endif
chE0: .res chnum
chE1: .res chnum
chE2: .res chnum

patzp: .res 4

patseq: .res chnum*2

temp: .res 5

note_n: .res chnum

note_pitch_lo: .res chnum
note_pitch_hi: .res chnum

macroIns: .res 3

vol_speed_lo: .res chnum
vol_speed_hi: .res chnum

vibrato_param: .res chnum
vibrato_phase: .res chnum

note_table_temp: .res 2
lin_frac: .res 1

inst_prev_note: .res chnum

ch: .res 1

nextpat: .res 1
patind: .res 1
jumppat: .res 1
tick: .res 1
.if VIRTUAL_TEMPO
tempo_accum: .res 2
tempo_num: .res 1
tempo_den: .res 1
.endif
effects_temp: .res 2
slide_amt: .res chnum
slide_amt_sign: .res chnum
slide_buffer_lo: .res chnum
slide_buffer_hi: .res chnum
note_dest: .res chnum
T1: .res 2
T2: .res 2
PRODUCT: .res 6
noise_freq: .res 1
noise_mask: .res 1
pmod_mask: .res 1
.if ECHO_ENABLE
echo_mask: .res 1
.endif
flags: .res 1
do_port: .res chnum
.if LEGATO_EFFECT
legato_delay: .res chnum
legato_amt: .res chnum
.endif
.if PORTA_NOTE
porta_gate: .res 1
.endif

.if WAVE_SYNTH
ws_outp: .res 2
ws_p1: .res 2
.if WS_USE_WAVE2
ws_p2: .res 2
.endif
ws_bp: .res 2
ws_cnt: .res 1
ws_oidx: .res 1
ws_bidx: .res 1
ws_tmp: .res 2
.if WS_USE_STAGE
ws_stage_tmp: .res 2
.endif
.endif

.segment "SPCIMAGE"
.align 256
.org $200
sample_dir:
  ; each directory entry is 4 bytes:
  ; a start address then a loop address
  .include "sampledir.s"
  nop  ; resync debugger's disassembly

.if LOOP_ENABLE
loop_start_lo: .res chnum
loop_start_hi: .res chnum
loop_end_lo: .res chnum
loop_end_hi: .res chnum
loop_count: .res chnum
.endif

mframeV: .res chnum
mframeA: .res chnum
mframeS: .res chnum
mframeD: .res chnum
mframeG: .res chnum
.if PAN_ENABLE
mframePL: .res chnum
mframePR: .res chnum
.endif
mframeN: .res 1
doMacroV: .res chnum
doMacroA: .res chnum
doMacroS: .res chnum
doMacroD: .res chnum
doMacroG: .res chnum
.if PAN_ENABLE
doMacroPL: .res chnum
doMacroPR: .res chnum
.endif
doMacroN: .res 1
insN: .res 1

.if MACRO_SPEED
.if MACRO_VOL
mspdV: .res chnum
.endif
.if MACRO_ARP
mspdA: .res chnum
.endif
.if MACRO_WAVE
mspdD: .res chnum
.endif
.if MACRO_SPEC
mspdS: .res chnum
.endif
.if MACRO_GAIN
mspdG: .res chnum
.endif
.if PAN_ENABLE
mspdPL: .res chnum
mspdPR: .res chnum
.endif
.if MACRO_NOISE
mspdN: .res 1
.endif
.endif

special: .res chnum

duty: .res chnum

dur: .res chnum

arp: .res chnum
absarp: .res chnum

isoff: .res chnum

vol: .res chnum
volm: .res chnum
volout: .res chnum
voloutl: .res chnum
voloutr: .res chnum
.if PAN_ENABLE
panl: .res chnum
panr: .res chnum
.endif

ins: .res chnum
inst_prev: .res chnum

didporta: .res chnum

legato: .res chnum

note_tick: .res chnum

finepitch: .res chnum
cut_dur: .res chnum
arpeff1: .res chnum
arpeff2: .res chnum
arpind: .res chnum
note_nums: .res chnum
delay_do: .res 1
note_delay: .res chnum
xt: .res 2
yt: .res 1
wav_length: .res chnum
cursamp: .res chnum

; Directory entries for the eight wave-synth voices. The DSP's wave
; source numbers point here, so this table must stay at $400.
.res $400-*
.align 4
wave_dir:
  .res 4*8
sample_mapped: .res chnum
sample_delta: .res chnum
.assert (wave_dir - sample_dir) + 4*8 <= 1024, error, "wave directory exceeds sample directory block"

.if WAVE_SYNTH
; The runtime synth owns one 16-sample BRR buffer per channel and one
; output array per channel. WS_MAX_WIDTH is the widest instrument in use.
ws_pos: .res chnum
ws_anim_odd: .res 1
.if WS_USE_STAGE
ws_stage_lo: .res chnum
ws_stage_hi: .res chnum
.endif
.if WS_USE_DIR
ws_dir: .res chnum
.endif
ws_div: .res chnum
ws_wl16: .res chnum
ws_wrap: .res chnum
.if WS_USE_MOD2
ws_wrapflag: .res 1
.endif
ws_ptr1_lo: .res chnum
ws_ptr1_hi: .res chnum
.if WS_USE_WAVE2
ws_ptr2_lo: .res chnum
ws_ptr2_hi: .res chnum
.endif
ws_outptr_lo: .res chnum
ws_outptr_hi: .res chnum
ws_brrptr_lo: .res chnum
ws_brrptr_hi: .res chnum
ws_dirty: .res chnum
ws_dirty_lo: .res chnum
ws_dirty_hi: .res chnum
ws_blkidx: .res 1
ws_duty_prev: .res chnum
ws_bit_table:
  .byte 1, 2, 4, 8, 16, 32, 64, 128
.if WS_EFFECT_PHASEMOD
ws_pm_mod: .res 16
ws_pm_v: .res 1
ws_pm_factor: .res 1
ws_pm_cache_lo: .res chnum
ws_pm_cache_hi: .res chnum
.endif
ws_ins: .res chnum
ws_buf: .res WS_BUF_TOTAL
ws_out: .res WS_OUT_TOTAL
ws_zero_raw:
  .byte 0
ws_dummy_brr:
  .byte $b3, 0, 0, 0, 0, 0, 0, 0, 0
.endif

vol_frac: .res chnum

tick_speeds: .res 16
speed_count: .res 1
speed_index: .res 1
.if EFFECT_NOTE_DELAY
delay_ptr: .res chnum*2
delay_save_pat: .res 2
delay_save_dur: .res 1
.endif

spc_entry:
  jsr initaddr
nexttick:
:
  lda TIMERVAL
  beq :-
  jsr playaddr
  jmp nexttick

on_ch:
    pha
    lda kon_mirror
    ora kon_table, x
    sta kon_mirror
.if SNES_ENV_REL || SNES_ENV_DEC || SNES_ENV_EXP
    ; a new note cancels a release still waiting for this tick's flush
    lda rel_pending
    and kon_table+8, x
    sta rel_pending
    lda rel_gain
    and kon_table+8, x
    sta rel_gain
.endif
    stx xt
    lda ins, x
    sta wav_length, x
    tax
.if MACRO_NOISE
    lda insNhas, x
    beq @skip
    stx insN
    lda #$ff
    sta doMacroN
    lda #0
    sta mframeN
.if MACRO_SPEED
    sta mspdN
.endif
@skip:
.endif

    ldx xt
    lda #$ff
    sta sample_mapped, x
.if WAVE_SYNTH
    lda ins, x
    tay
    lda insWSDyn, y
    beq :+
    jsr ws_note_on
:
.endif
    pla
    rts

load_ins_env:
  lda ins, x
  tay
  lda insEL, y
  sta temp+2
  lda insEH, y
  sta temp+3
  ldy #0
  ldya temp+2
  sta chE0, x
  iny
  ldya temp+2
  sta chE1, x
  lda #0
  sta chE2, x
  ; Load the release byte from the envelope table while temp+2 still
  ; points there. The special-macro block below reuses temp+2, so reading
  ; it afterwards picked up the EX1 macro table instead (usually 0).
  lda ins, x
  tay
  lda insM, y
  and #3
  beq :+
  ldy #2
  ldya temp+2
  sta chE2, x
:
.if MACRO_SPEC
  lda ins, x
  tay
  lda insSL, y
  sta temp+2
  lda insSH, y
  sta temp+3
  ldy #0
  ldya temp+2
  cmp #$ff
  beq :+
  sta special, x
  and #1
  bne :+
  jsr write_noise_mask
:
.endif
  rts

.macro add_off_ch
    .local skip, do_koff
    pha
    stx xt
    sty yt
    lda ins, x
    tax
    lda insM, x
    and #3
    tay
.if SNES_ENV_DIRECT || SNES_ENV_GAIN
.if SNES_ENV_DIRECT
    cmp #0
    beq do_koff
.endif
.if SNES_ENV_GAIN
    cpy #3
    beq do_koff
.endif
.endif
.if SNES_ENV_REL || SNES_ENV_DEC || SNES_ENV_EXP
    ldx xt
    lda rel_pending
    ora kon_table, x
    sta rel_pending
.endif
.if SNES_ENV_DEC || SNES_ENV_EXP
    ; Modes 1 and 2 reach this point; only mode 2 releases through
    ; the gain register, mode 1 writes the sustain register instead.
    cpy #1
    beq skip
    ldx xt
    lda rel_gain
    ora kon_table, x
    sta rel_gain
.endif
.if SNES_ENV_DIRECT || SNES_ENV_GAIN
    jmp skip
do_koff:
    ldx xt
    lda koff_mirror
    ora kon_table, x
    sta koff_mirror
.endif
skip:
    ldx xt
    ldy yt
    pla
.endmacro

; Release is applied during the tick's register flush, next to the
; per-channel envelope writes, so a note-off lands on the same SPC frame
; as Furnace's writeEnv instead of several milliseconds early.
.if SNES_ENV_REL || SNES_ENV_DEC || SNES_ENV_EXP
flush_rel:
  lda rel_pending
  beq flush_rel_done
  ldx #chnum-1
flush_rel_loop:
  lda rel_pending
  and kon_table, x
  beq flush_rel_next
.if SNES_ENV_DEC || SNES_ENV_EXP
  lda rel_gain
  and kon_table, x
  beq flush_rel_adsr
  ; decrease-gain release: switch the voice out of ADSR into gain mode
  txa
  xcn a
  ora #7
  sta DSPADDR
  lda chE2, x
  sta DSPDATA
  txa
  xcn a
  ora #5
  sta DSPADDR
  lda #0
  sta DSPDATA
  jmp flush_rel_next
flush_rel_adsr:
.endif
  txa
  xcn a
  ora #6
  sta DSPADDR
  lda chE2, x
  sta DSPDATA
flush_rel_next:
  lda rel_pending
  and kon_table+8, x
  sta rel_pending
.if SNES_ENV_DEC || SNES_ENV_EXP
  lda rel_gain
  and kon_table+8, x
  sta rel_gain
.endif
  dex
  bpl flush_rel_loop
flush_rel_done:
  rts
.endif

off_ch:
  add_off_ch
  rts

kon_table:
.repeat 8, I
    .byte 1<<I
.endrepeat
.repeat 8, I
    .byte 255^(1<<I)
.endrepeat

table_1_to_ff:
table_fil:
  .byte 0
  .res 15, $ff

.proc initaddr
  ldy #$7F
  lda #DSP_LVOL  ; overall output volume left
  stya DSPADDR
  lda #DSP_RVOL  ; overall output volume right
  stya DSPADDR

  ; Disable the APU features we're not using
.if ECHO_ENABLE
  ldy echo_info
  sty flags
  lda flags
  ora #32          ; echo stays off until its buffer has been cleared
  tay
.else
  lda #32
  sta flags
  ldy #32
.endif
  lda #DSP_FLAGS
  stya DSPADDR
  ldy #$00
  lda #DSP_KEYON  ; Clear key on
  stya DSPADDR
  lda #DSP_FMCH   ; Clear frequency modulation
  stya DSPADDR

  dey
  lda #DSP_KEYOFF  ; Key off everything
  stya DSPADDR
  iny

  ldy #%00000000
  sty noise_mask
  sty pmod_mask
.if ECHO_ENABLE
  sty echo_mask
.endif
  lda #DSP_NOISECH  ; LFSR noise on no channels
  stya DSPADDR
.if ECHO_ENABLE
  ldy #0
  lda #DSP_ECHOCH  ; Echo on no channels
  stya DSPADDR
.endif

  lda #DSP_KEYOFF
  ldy #0
  stya DSPADDR
  lda #DSP_KEYON
  sta DSPADDR

  lda #DSP_SAMPDIR  ; set sample directory start address
  ldy #>sample_dir
  stya DSPADDR

.if ECHO_ENABLE
  ; The SNES echo buffer is ordinary APU RAM. Clear it before enabling
  ; echo so feedback cannot amplify stale RAM contents at startup.
  lda echo_info
  and #32
  bne clear_echo_done
  lda echo_info+4
  beq clear_echo_done
  lda #0
  sta temp
  lda echo_info+13
  sta temp+1
  ldy #0
clear_echo_page:
  lda #0
  sta (<temp),y
  iny
  bne clear_echo_page
  inc temp+1
  lda temp+1
  cmp #$f8
  bne clear_echo_page
clear_echo_done:
.endif

.if ECHO_ENABLE
  lda echo_info
  and #32
  bne skip_echo

  ldx #7
:
  txa
  xcn a
  ora #$0f
  sta DSPADDR
  lda echo_info+5, x
  sta DSPDATA
  dex
  bpl :-


  ldy echo_info+3
  lda #DSP_ECHOFB  ; overall output volume left
  stya DSPADDR


  ldy echo_info+13
  lda #DSP_ECHOSTRT
  stya DSPADDR

  ldy echo_info+4
  lda #DSP_ECHODEL
  stya DSPADDR
  
  ldy echo_info+1
  lda #DSP_LECHOVOL  ; overall output volume left
  stya DSPADDR
  ldy echo_info+2
  lda #DSP_RECHOVOL  ; overall output volume right
  stya DSPADDR
skip_echo:
  lda flags
  ldx #DSP_FLAGS
  stx DSPADDR
  sta DSPDATA
.endif

  lda #8000/TIMER_HZ  ; S-Pently will use 125 Hz
  sta TIMERPERIOD
  lda #%10000001
  sta TIMEREN
  lda TIMERVAL

  lda #SPEED_COUNT
  sta speed_count
  lda #SPEED_COUNT-1
  sta speed_index

  ldx #SPEED_COUNT-1
:
  lda ticks_init, x
  sta tick_speeds, x
  dex
  bpl :-
.if VIRTUAL_TEMPO
  lda #VIRTUAL_TEMPO_N
  sta tempo_num
  lda #VIRTUAL_TEMPO_D
  sta tempo_den
  lda #0
  sta tempo_accum
  sta tempo_accum+1
.endif

  lda #0
  sta doMacroN
  sta patind
  sta mframeN
  sta delay_do
.if PORTA_NOTE
  sta porta_gate
.endif
  ldx #chnum-1
init_chan_loop:
  lda #$7f
  sta vol, x
  sta volm, x
.if PAN_ENABLE
  sta panl, x
  sta panr, x
.endif
  lda #$80
  sta finepitch, x
  lda #1
  sta dur, x
  lda #$ff
  sta note_delay, x
  sta cut_dur, x
  sta isoff, x
  lda #0
  sta wav_length, x
  sta special, x
  sta didporta, x
  sta vol_speed_lo, x
  sta vol_speed_hi, x
  sta vol_frac, x
  sta ins, x
  sta inst_prev, x
  sta arp, x
  sta slide_amt, x
  sta slide_amt_sign, x
  sta slide_buffer_lo, x
  sta slide_buffer_hi, x
  sta vibrato_phase, x
  sta vibrato_param, x
  sta note_dest, x
  sta mframeA, x
  sta mframeD, x
  sta mframeG, x
  sta mframeS, x
  sta mframeV, x
.if PAN_ENABLE
  sta mframePL, x
  sta mframePR, x
.endif
  sta doMacroA, x
  sta doMacroD, x
  sta doMacroG, x
  sta doMacroS, x
  sta doMacroV, x
.if PAN_ENABLE
  sta doMacroPL, x
  sta doMacroPR, x
.endif
  sta sample_mapped, x
.if LEGATO_EFFECT
  sta legato_delay, x
  sta legato_amt, x
.endif
  lda #4
  sta note_tick, x
  dex
  bmi init_chan_done
  jmp init_chan_loop
init_chan_done:

.if ECHO_ENABLE
  ; initialize the EON register
  ldx #0
  ldy echo_info+14 ; echoMask
:
  ; set bit 1 to echo mask 
  tya
  and #1
  asl
  sta special, x

  tya
  lsr
  tay

  inx
  cpx #chnum
  bne :-
.endif

  ldx #0
  stx koff_mirror
  stx patind
  jsr set_patseq
  ldx #chnum-1
:
  lda #1
  sta dur, x
  dex
  cpx #$ff
  bne :-

  lda #0
  sta tick
  sta jumppat


  lda #0
  ldx #$4c
  stx DSPADDR
  sta DSPDATA
  sta kon_mirror
  rts
.endproc

.macro get_patzp
  ;incw patzp
  .byte $3a, <patzp
  lda (<patzp), y
.endmacro

.macro add_09xx
effectE0:
  get_patzp
  sta tick_speeds
  jmp begnote
.endmacro


.macro add_0Fxx
effectE1:
  get_patzp
  sta tick_speeds+1
  jmp begnote
.endmacro

.macro add_0Bxx
effectED:
  get_patzp
  sta patind
  lda #$ff
  sta jumppat
  jmp begnote
.endmacro


.if EFFECT_ARP
.macro add_00xx
effectE2:
  get_patzp
  sta effects_temp+1
  ldx ch
  lda #0
  sta arpind, x
  lda effects_temp+1
  and #$0f
  sta arpeff2, x
  lda effects_temp+1
  lsr
  lsr
  lsr
  lsr
  sta arpeff1, x
  jmp begnote
.endmacro
.endif


.macro add_01xx
effectE3:
  get_patzp
  ldx ch
  sta slide_amt, x
  lda #$ff
  sta slide_amt_sign, x
  ldx ch
.if LINEAR_PITCH
  lda #NOTE_MAX
.else
  lda #NOTE_BASE+88
.endif
  sta note_dest, x
  lda #$01
  sta didporta, x
  lda #PORT_STEPS
  sta do_port, x
  jmp begnote
.endmacro

.macro add_02xx
effectE4:
  get_patzp
  ldx ch
  sta slide_amt, x
  lda #$00
  sta slide_amt_sign, x
  ldx ch
.if LINEAR_PITCH
  lda #NOTE_BASE
.else
  lda #NOTE_BASE+8
.endif
  sta note_dest, x
  lda #$01
  sta didporta, x
  lda #PORT_STEPS
  sta do_port, x
  jmp begnote
.endmacro

.macro add_03xx
  .local eq_up, eq_down
effectE5:
  get_patzp
  ldx ch
  sta slide_amt, x
  ldy #0
  get_patzp
  ldx ch
  clc
  adc sample_delta, x
  bpl :+
  lda #0
:
  jsr clamp_note
  sta note_dest, x
.if PORTA_NOTE
  lda porta_gate
  ora kon_table, x
  sta porta_gate
  lda isoff, x
  beq :+
  ; the voice is silent: start it at the target instead of sliding
  lda #0
  sta slide_amt, x
  sta slide_amt_sign, x
  sta do_port, x
  sta didporta, x
  jmp begnote
:
.endif

  lda note_n, x
  cmp note_dest, x
  bne :+
  ; Same note as the slide target: the pitch may still be offset by a
  ; previous pitch slide, so unwind that offset instead of doing nothing.
  lda slide_buffer_hi, x
  bmi eq_up
  ora slide_buffer_lo, x
  bne eq_down
  lda #0
  sta slide_amt, x
  sta slide_amt_sign, x
  jmp begnote
eq_down:
  lda #$00
  sta slide_amt_sign, x
  lda #$01
  sta didporta, x
  lda #PORT_STEPS
  sta do_port, x
  jmp begnote
eq_up:
  lda #$ff
  sta slide_amt_sign, x
  lda #$01
  sta didporta, x
  lda #PORT_STEPS
  sta do_port, x
  jmp begnote
:
  bcc :+
  lda #$00
  sta slide_amt_sign, x
  lda #$01
  sta didporta, x
  lda #PORT_STEPS
  sta do_port, x
  jmp begnote
:
  lda #$ff
  sta slide_amt_sign, x
  lda #$01
  sta didporta, x
  lda #PORT_STEPS
  sta do_port, x
  jmp begnote
.endmacro

.macro add_04xx
effectE6:
  get_patzp
  ldx ch
  sta vibrato_param, x
  jmp begnote
.endmacro

.macro add_E1xx
effectE9:
  get_patzp
  ldx ch
  asl
  asl
  sta slide_amt, x
  lda #$ff
  sta slide_amt_sign, x
  ldy #0
  get_patzp
  ldx ch
  sta note_dest, x
  lda #$81
  sta didporta, x
  lda #PORT_STEPS
  sta do_port, x
  jmp begnote
.endmacro

.macro add_E2xx
effectEA:
  get_patzp
  ldx ch
  asl
  asl
  sta slide_amt, x
  lda #$00
  sta slide_amt_sign, x
  ldy #0
  get_patzp
  ldx ch
  sta note_dest, x
  lda #$81
  sta didporta, x
  lda #PORT_STEPS
  sta do_port, x
  jmp begnote
.endmacro


.macro add_E5xx
effectEB:
  get_patzp
  ldx ch
  sta finepitch, x
  jmp begnote
.endmacro

.if LEGATO_EFFECT
effectFA:
  get_patzp
  ldx ch
  sta legato_delay, x
  ldy #0
  get_patzp
  sta legato_amt, x
  jmp begnote
.endif

.macro add_ECxx
effectEC:
  get_patzp
  ldx ch
  sta cut_dur, x
  incx cut_dur
  jmp begnote
.endmacro

.if EFFECT_NOTE_DELAY
.macro add_EDxx
effectEE:
  lda delay_do
  beq skip_delay2
  ; delayed replay: consume delay and skip arguments
  get_patzp
  get_patzp
  get_patzp
  jmp begnote
skip_delay2:
  get_patzp          ; delay
  sta temp+4
  get_patzp          ; distance to next row, low
  sta temp
  get_patzp          ; distance to next row, high
  sta temp+1

  ldx ch
  lda temp+4
  cmp #0
  beq skip_delay_now
  cmp #$ff
  bne :+
  lda #$fe
  sta temp+4
:
  txa
  asl a
  tay
  lda patseq, y
  sta delay_ptr, y
  lda patseq+1, y
  sta delay_ptr+1, y
  clc
  lda patzp
  adc temp
  sta patseq, y
  lda patzp+1
  adc temp+1
  sta patseq+1, y
  lda temp+4
  sta note_delay, x
  lda #1
  sta dur, x
  rts
skip_delay_now:
  jmp begnote
.endmacro
.endif


.if EFFECT_LEGATO
.macro add_EAxx
effectEF:
  ldx ch
  lda #0
  sta legato, x
  jmp begnote

effectF0:
  ldx ch
  lda #$ff
  sta legato, x
  jmp begnote
.endmacro
.endif

.if EFFECT_VOLSLIDE
.macro add_0Axx
effectF3:
  get_patzp
  ldx ch
  sta vol_speed_lo, x
  get_patzp
  sta vol_speed_hi, x
  jmp begnote
.endmacro
.endif


.if EFFECT_WAVE
.macro add_10xx
effectF4:
  get_patzp
  ldx ch
  sta duty, x
  jmp begnote
.endmacro
.endif

write_noise_mask:
  lda #1
  sta T1
  lda noise_mask
  sta T2
  ldx #0
noise_mask_loop:
  lda special, x
  and #1
  beq noise_mask_next
  lda T2
  ora T1
  sta T2
noise_mask_next:
  asl T1
  inx
  cpx #8
  bne noise_mask_loop
  lda T2
  ldx #DSP_NOISECH
  stx DSPADDR
  sta DSPDATA
  rts

.if EFFECT_NOISE_TOGGLE
.macro add_11xx
effectF5:
  get_patzp
  ldx ch
  and #1
  cmp #1
  beq :+

  lda noise_mask
  and kon_table+8, x
  sta noise_mask
  jsr write_noise_mask
  jmp begnote
:
  lda noise_mask
  ora kon_table, x
  sta noise_mask
  jmp begnote
.endmacro
.endif

.if ECHO_TOGGLE
.macro add_12xx
effectF8:
  get_patzp
  ldx ch
  and #1
  cmp #1
  beq :+

  lda echo_mask
  and kon_table+8, x
  sta echo_mask
  jmp begnote
:
  lda echo_mask
  ora kon_table, x
  sta echo_mask
  jmp begnote
.endmacro
.endif

.if EFFECT_NOISE_FREQ
.macro add_1Dxx
effectF6:
  get_patzp
  sta noise_freq
  jmp begnote
.endmacro
.endif

.macro set_pmod
  .local skip
  get_patzp
  ldx ch
  and #1
  cmp #1
  beq skip

  lda pmod_mask
  and kon_table+8, x
  sta pmod_mask
  jmp begnote
skip:
  lda pmod_mask
  ora kon_table, x
  sta pmod_mask
.endmacro

; EExx (used in unflavoured stock cube for the main cube part)
.macro add_ext
effectF7:
  get_patzp
  cmp #$00
  bne :+
  set_pmod
:
  jmp begnote
.endmacro


add_09xx
add_0Fxx
.if EFFECT_ARP
add_00xx
.endif
add_01xx
add_02xx
add_03xx
add_04xx
.if EFFECT_VOLSLIDE
add_0Axx
.endif
add_0Bxx
.if EFFECT_WAVE
add_10xx
.endif
.if EFFECT_NOISE_TOGGLE
add_11xx
.endif
.if ECHO_TOGGLE
add_12xx
.endif
.if EFFECT_NOISE_FREQ
add_1Dxx
.endif
add_E1xx
add_E2xx
add_E5xx
.if EFFECT_LEGATO
add_EAxx
.endif
add_ECxx
.if EFFECT_NOTE_DELAY
add_EDxx
.endif
add_ext

; Effects that are not used in this song still have table slots. Point
; them at a shared no-op that consumes nothing extra and continues.
.if !EFFECT_VOLSLIDE
effectF3 = effect_nop
.endif
.if !EFFECT_WAVE
effectF4 = effect_nop
.endif
.if !EFFECT_NOISE_TOGGLE
effectF5 = effect_nop
.endif
.if !EFFECT_NOISE_FREQ
effectF6 = effect_nop
.endif
.if !EFFECT_LEGATO
effectEF = effect_nop
effectF0 = effect_nop
.endif
.if !EFFECT_NOTE_DELAY
effectEE = effect_nop
.endif
.if !EFFECT_ARP
effectE2 = effect_nop
.endif
effect_nop:
  jmp begnote

other_effects:
  lda effects_temp
.if EFFECT_ADSR_A || EFFECT_ADSR_D || EFFECT_ADSR_S || EFFECT_ADSR_R || EFFECT_VTEMPO
  cmp #$F9
  beq f9_dispatch
.endif
.if LEGATO_EFFECT
  cmp #$FA
  bne :+
  jmp effectFA
:
.endif
  jmp check_fb
.if EFFECT_ADSR_A || EFFECT_ADSR_D || EFFECT_ADSR_S || EFFECT_ADSR_R || EFFECT_VTEMPO
f9_dispatch:
  get_patzp
  sta temp
  get_patzp
  sta temp+1
  ldx ch
  lda temp
.if EFFECT_VTEMPO
  cmp #4
  beq vtempo_num
  cmp #5
  beq vtempo_den
.endif
.if EFFECT_ADSR_A
  beq adsr_attack
.endif
.if EFFECT_ADSR_D
  cmp #1
  beq adsr_decay
.endif
.if EFFECT_ADSR_S
  cmp #2
  beq adsr_sustain
.endif
.if EFFECT_ADSR_R
  cmp #3
  bne :+
  jmp adsr_release
:
.endif
  jmp begnote
.endif

.if EFFECT_ADSR_A
adsr_attack:
  lda temp+1
  and #15
  sta temp+2
  lda chE0, x
  and #$f0
  ora temp+2
  sta chE0, x
  txa
  xcn a
  ora #5
  sta DSPADDR
  lda chE0, x
  sta DSPDATA
  jmp begnote
.endif

.if EFFECT_ADSR_D
adsr_decay:
  lda temp+1
  and #7
  asl a
  asl a
  asl a
  asl a
  sta temp+2
  lda chE0, x
  and #$8f
  ora temp+2
  sta chE0, x
  txa
  xcn a
  ora #5
  sta DSPADDR
  lda chE0, x
  sta DSPDATA
  jmp begnote
.endif

.if EFFECT_ADSR_S
adsr_sustain:
  lda temp+1
  and #7
  asl a
  asl a
  asl a
  asl a
  asl a
  sta temp+2
  lda chE1, x
  and #$1f
  ora temp+2
  sta chE1, x
  lda ins, x
  tay
  lda insM, y
  and #3
  cmp #1
  bne adsr_sustain_write
  lda chE2, x
  and #$1f
  ora temp+2
  sta chE2, x
adsr_sustain_write:
  txa
  xcn a
  ora #6
  sta DSPADDR
  lda chE1, x
  sta DSPDATA
  jmp begnote
.endif

.if EFFECT_ADSR_R
adsr_release:
  lda temp+1
  and #31
  sta temp+2
  lda ins, x
  tay
  lda insM, y
  and #3
  cmp #0
  beq adsr_release_direct
  cmp #1
  beq adsr_release_mode1
  cmp #2
  beq adsr_release_mode2
  jmp begnote
adsr_release_mode1:
  lda chE2, x
  and #$e0
  ora temp+2
  sta chE2, x
  jmp begnote
adsr_release_mode2:
  lda chE2, x
  and #$e0
  ora temp+2
  sta chE2, x
  jmp begnote
adsr_release_direct:
  lda chE1, x
  and #$e0
  ora temp+2
  sta chE1, x
  txa
  xcn a
  ora #6
  sta DSPADDR
  lda chE1, x
  sta DSPDATA
  jmp begnote
.endif

.if EFFECT_VTEMPO
vtempo_num:
  lda temp+1
  beq :+
  sta tempo_num
:
  jmp begnote

vtempo_den:
  lda temp+1
  beq :+
  sta tempo_den
:
  jmp begnote
.endif

check_fb:
  cmp #$FB
  bne :+
  ldx ch
  get_patzp
  sta ins, x
  jsr load_ins_env
  jmp begnote
:
  cmp #$FC
  bne :+
  get_patzp
  ldx ch
  sta vol, x
  lda #0
  sta vol_frac, x
  jmp begnote
:

  cmp #$FD
  beq note_off
  cmp #$FE
  bne :+
note_off:
  ldx ch
  lda #$ff
  sta isoff, x
  jsr off_ch
  lda #1
  sta dur, x
  ldy #0
  jmp end_advance
:
 lda effects_temp
 cmp #224
 bcs :+
 jmp cont_advance
:

 lda effects_temp
 and #$1f
 tax
 lda eff_lo, x
 sta effect_smc+1
 lda eff_hi, x
 sta effect_smc+2
 ldx ch
 lda effects_temp
effect_smc:
 jmp cont_advance

.if PAN_ENABLE
effectE7:
  get_patzp
  ldx ch
  sta panl, x
  ldy #0
  get_patzp
  ldx ch
  sta panr, x
  jmp begnote

effectE8:
  get_patzp
  sta temp
  ldx ch
  and #$80
  beq :+
  lda temp
  and #$7f
  sta panr, x
  jmp begnote
:
  lda temp
  sta panl, x
  jmp begnote
.else
effectE7:
effectE8:
  jmp begnote
.endif


.if EFFECT_PITCH_STOP
effectF1:
  ldx ch
  lda #$00
  sta slide_amt_sign, x
  sta slide_amt, x
  sta note_dest, x
  lda #$01
  sta didporta, x
  jmp begnote
.endif

.if EFFECT_VIBRATO_STOP
effectF2:
  ldx ch
  lda #0
  sta vibrato_param, x
  sta vibrato_phase, x
  jmp begnote
.endif

.if !EFFECT_PITCH_STOP
effectF1 = effect_nop
.endif
.if !EFFECT_VIBRATO_STOP
effectF2 = effect_nop
.endif

eff_lo:
.repeat EFFECT_COUNT, I
    ; i use .ident to automatically make jump tables for effects
    .lobytes .ident(.concat ("effect", .sprintf("%02X",I+$e0)))
.endrepeat
eff_hi:
.repeat EFFECT_COUNT, I
    ; i use .ident to automatically make jump tables for effects
    .hibytes .ident(.concat ("effect", .sprintf("%02X",I+$e0)))
.endrepeat

.macro add_advance_routine
advance:
  .local skipD, noIns, noVol, beg, blank2, blank3, hasNote, wait, note_off, porta_skip, note_store, ext_trigger
beg:
  lda ch
  asl a
  tax
  lda patseq, x
  sta patzp
  lda patseq+1, x
  sta patzp+1
  ldx ch
  lda dur, x
  dec a
  sta dur, x
  beq begnote
  jmp end_advance
begnote:
.if LOOP_ENABLE
  ldx ch
  lda loop_count, x
  beq loop_check_done
  lda patzp
  cmp loop_end_lo, x
  bne loop_check_done
  lda patzp+1
  cmp loop_end_hi, x
  bne loop_check_done
  lda loop_count, x
  dec a
  sta loop_count, x
  lda loop_start_lo, x
  sta patzp
  lda loop_start_hi, x
  sta patzp+1
loop_check_done:
.endif

  ldy #0
  get_patzp
  sta temp
  sta effects_temp
  and #$80
  bne :+
  jmp wait
:
  lda temp
  cmp #$ff
  bne :+
  jmp blank2
:
  jmp other_effects
cont_advance:
.if PORTA_NOTE
  ldx ch
  lda porta_gate
  and kon_table, x
  beq porta_skip
  lda porta_gate
  and kon_table+8, x
  sta porta_gate
  lda isoff, x
  bne porta_skip
  ; 03xx on a sounding channel: keep the voice and slide from the
  ; current note instead of retriggering at the target.
  lda #1
  sta dur, x
  ldy #0
  jmp end_advance
porta_skip:
.endif
  lda temp
  and #$7f
  ldx ch
  clc
  adc #NOTE_BASE
note_store:
  sta note_n, x
.if WAVE_DEFAULT
  lda ins, x
  tay
  lda insWD, y
  sta duty, x
.endif
  lda note_tick, x
  cmp #96
  bne :+
  lda didporta, x
  bne :+
  lda #0
  sta slide_amt, x
  sta slide_amt_sign, x
  sta do_port, x
:
  lda legato, x
  bne :+
  lda #0
  sta mframeV, x
  sta mframeA, x
  sta mframeD, x
  sta mframeG, x
  sta mframeS, x
.if PAN_ENABLE
  sta mframePL, x
  sta mframePR, x
.endif
.if MACRO_SPEED
.if MACRO_VOL
  sta mspdV, x
.endif
.if MACRO_ARP
  sta mspdA, x
.endif
.if MACRO_WAVE
  sta mspdD, x
.endif
.if MACRO_SPEC
  sta mspdS, x
.endif
.if MACRO_GAIN
  sta mspdG, x
.endif
.if PAN_ENABLE
  sta mspdPL, x
  sta mspdPR, x
.endif
.endif
  sta isoff, x
  jsr on_ch
  lda #$ff
  sta doMacroA, x
  sta doMacroV, x
  sta doMacroD, x
  sta doMacroG, x
  sta doMacroS, x
.if PAN_ENABLE
  sta doMacroPL, x
  sta doMacroPR, x
.endif

:
  lda #0
  sta slide_buffer_lo, x
  sta slide_buffer_hi, x
  sta note_tick, x
  ldx ch
  lda #1
  sta dur, x
  ldy #0
  jmp end_advance

wait:
  lda temp
  cmp #$7f
  bne :+
  ; extended note: the next byte is an already-biased note index
  ldx ch
  get_patzp
.if LOOP_ENABLE
  cmp #$80
  bcs loop_cmd
.endif
  sta temp+4
.if PORTA_NOTE
  lda porta_gate
  and kon_table, x
  beq ext_trigger
  lda porta_gate
  and kon_table+8, x
  sta porta_gate
  lda isoff, x
  bne ext_trigger
  ; 03xx on a sounding channel: keep the voice and slide to the target
  lda #1
  sta dur, x
  ldy #0
  jmp end_advance
ext_trigger:
.endif
  lda temp+4
  jmp note_store
.if LOOP_ENABLE
loop_cmd:
  and #$7f
  dec a
  sta loop_count, x
  get_patzp
  sta T1
  get_patzp
  sta T1+1
  lda patzp
  sta loop_start_lo, x
  lda patzp+1
  sta loop_start_hi, x
  clc
  lda patzp
  adc T1
  sta loop_end_lo, x
  lda patzp+1
  adc T1+1
  sta loop_end_hi, x
  jmp begnote
.endif
:
  lda temp
  and #$40
  beq :+
  ldx ch
  lda temp
  and #$3f
  sta ins, x
  jsr load_ins_env
  jmp begnote
:
  lda temp
  ldx ch
  sta dur, x
blank2:
  lda temp
  cmp #$ff
  bne end_advance

  lda #$ff
  sta nextpat

end_advance:
  lda ch
  asl a
  tax
  lda patzp
  sta patseq, x
  lda patzp+1
  sta patseq+1, x
  rts
.endmacro

add_advance_routine

.if MACRO_ARP
.macro add_insarp
insarp:
  .local end, skip1, beg, skip2, process
beg:
  ldx ch
  lda doMacroA, x
  bne :+
  jmp end
:
.if MACRO_SPEED
  lda mspdA, x
  beq :+
  decx mspdA
  rts
:
  lda ins, x
  tay
  lda insAspd, y
  sta mspdA, x
  decx mspdA
.endif
process:
  ldx ch
  lda ins, x
  tay
  lda insAL, y
  sta macroIns
  lda insAH, y
  sta macroIns+1
  ldx ch
  lda mframeA, x
  tay
  ldya macroIns
  cmp #$fe
  beq skip2
  cmp #$ff
  bne skip1
  iny
  ldya macroIns
  cmp #$ff
  beq :+
  sta mframeA, x
  jmp process
:
  lda #0
  sta doMacroA, x
  rts
skip1:
  sec
  sbc #128
  sta arp, x
  lda #0
  sta absarp, x
  incx mframeA
  rts
skip2:
  iny
  ldya macroIns
  sta arp, x
  lda #$ff
  sta absarp, x
  incx mframeA
  incx mframeA
end:
  rts
.endmacro

add_insarp
.endif

.if MACRO_WAVE
.macro add_insduty
insduty:
  .local end, skip1, beg, skip2, process
beg:
  ldx ch
  lda doMacroD, x
  beq end
.if MACRO_SPEED
  lda mspdD, x
  beq :+
  decx mspdD
  rts
:
  lda ins, x
  tay
  lda insDspd, y
  sta mspdD, x
  decx mspdD
.endif
process:
  ldx ch
  lda ins, x
  tay
  lda insDL, y
  sta macroIns
  lda insDH, y
  sta macroIns+1
  ldx ch
  lda mframeD, x
  tay
  ldya macroIns
  sta temp
  cmp #$ff
  bne skip1
  iny
  ldya macroIns
  cmp #$ff
  beq :+
  sta mframeD, x
  jmp process
:
  lda #0
  sta doMacroD, x
  rts
skip1:
  lda temp
  ldx ch
  sta duty, x
  incx mframeD
end:
  rts
.endmacro

add_insduty
.endif

.if MACRO_VOL
.macro add_insvol
insvol:
  .local end, skip1, beg, skip2, process
beg:
  ldx ch
  lda doMacroV, x
  beq end
.if MACRO_SPEED
  lda mspdV, x
  beq :+
  decx mspdV
  rts
:
  lda ins, x
  tay
  lda insVspd, y
  sta mspdV, x
  decx mspdV
.endif
process:
  ldx ch
  lda ins, x
  tay
  lda insVL, y
  sta macroIns
  lda insVH, y
  sta macroIns+1
  ldx ch
  lda mframeV, x
  tay
  ldya macroIns
  sta temp
  cmp #$ff
  bne skip1
  iny
  ldya macroIns
  cmp #$ff
  beq :+
  sta mframeV, x
  jmp process
:
  lda #0
  sta doMacroV, x
  rts
skip1:
  lda temp
  ldx ch
  sta volm, x
  incx mframeV
end:
  rts
.endmacro

add_insvol
.endif

.if MACRO_SPEC
.macro add_insspec
insspec:
  .local end, skip1, beg, skip2, process
beg:
  ldx ch
  lda doMacroS, x
  beq end
.if MACRO_SPEED
  lda mspdS, x
  beq :+
  decx mspdS
  rts
:
  lda ins, x
  tay
  lda insSspd, y
  sta mspdS, x
  decx mspdS
.endif
process:
  ldx ch
  lda ins, x
  tay
  lda insSL, y
  sta macroIns
  lda insSH, y
  sta macroIns+1
  ldx ch
  lda mframeS, x
  tay
  ldya macroIns
  sta temp
  cmp #$ff
  bne skip1
  iny
  ldya macroIns
  cmp #$ff
  beq :+
  sta mframeS, x
  jmp process
:
  lda #0
  sta doMacroS, x
  rts
skip1:
  lda temp
  ldx ch
  sta special, x
  incx mframeS
end:
  rts
.endmacro

add_insspec
.endif

.if MACRO_GAIN
.macro add_insgain
insgain:
  .local end, skip1, beg, skip2, process
beg:
  ldx ch
  lda doMacroG, x
  beq end
  lda ins, x
  tay
  lda insM, y
  and #3
  cmp #3
  beq :+
  lda #0
  sta doMacroG, x
  rts
:
.if MACRO_SPEED
  lda mspdG, x
  beq :+
  decx mspdG
  rts
:
  lda ins, x
  tay
  lda insGspd, y
  sta mspdG, x
  decx mspdG
.endif
process:
  lda insGL, y
  sta macroIns
  lda insGH, y
  sta macroIns+1
  ldx ch
  lda mframeG, x
  tay
  ldya macroIns
  sta temp
  cmp #$ff
  bne skip1
  iny
  ldya macroIns
  cmp #$ff
  beq :+
  sta mframeG, x
  jmp process
:
  lda #0
  sta doMacroG, x
  rts
skip1:
  lda temp
  pha
  txa
  xcn a
  ora #7
  sta DSPADDR
  pla
  sta DSPDATA
  incx mframeG
end:
  rts
.endmacro

add_insgain
.endif

.if PAN_ENABLE
.macro add_inspanl
inspanl:
  .local end, skip1, beg, done, process
beg:
  ldx ch
  lda doMacroPL, x
  beq end
.if MACRO_SPEED
  lda mspdPL, x
  beq :+
  decx mspdPL
  rts
:
  lda ins, x
  tay
  lda insPLspd, y
  sta mspdPL, x
  decx mspdPL
.endif
process:
  lda ins, x
  tay
  lda insPLL, y
  sta macroIns
  lda insPLH, y
  sta macroIns+1
  lda mframePL, x
  tay
  ldya macroIns
  sta temp
  cmp #$ff
  bne skip1
  iny
  ldya macroIns
  cmp #$ff
  beq done
  sta mframePL, x
  jmp process
done:
  lda #0
  sta doMacroPL, x
  rts
skip1:
  lda temp
  ldx ch
  sta panl, x
  incx mframePL
end:
  rts
.endmacro

add_inspanl

.macro add_inspanr
inspanr:
  .local end, skip1, beg, done, process
beg:
  ldx ch
  lda doMacroPR, x
  beq end
.if MACRO_SPEED
  lda mspdPR, x
  beq :+
  decx mspdPR
  rts
:
  lda ins, x
  tay
  lda insPRspd, y
  sta mspdPR, x
  decx mspdPR
.endif
process:
  lda ins, x
  tay
  lda insPRL, y
  sta macroIns
  lda insPRH, y
  sta macroIns+1
  lda mframePR, x
  tay
  ldya macroIns
  sta temp
  cmp #$ff
  bne skip1
  iny
  ldya macroIns
  cmp #$ff
  beq done
  sta mframePR, x
  jmp process
done:
  lda #0
  sta doMacroPR, x
  rts
skip1:
  lda temp
  ldx ch
  sta panr, x
  incx mframePR
end:
  rts
.endmacro

add_inspanr
.endif

.if MACRO_NOISE
.macro add_insnois
insnois:
  .local end, skip1, beg, skip2, process
beg:
  lda doMacroN
  beq end
.if MACRO_SPEED
  lda mspdN
  beq :+
  dec a
  sta mspdN
  rts
:
  lda insN
  tay
  lda insNspd, y
  sta mspdN
  dec a
  sta mspdN
.endif
process:
  ldy insN
  lda insNL, y
  sta macroIns
  lda insNH, y
  sta macroIns+1
  ldy mframeN
  ldya macroIns
  sta temp
  cmp #$ff
  bne skip1
  iny
  ldya macroIns
  cmp #$ff
  beq :+
  sta mframeN
  jmp process
:
  lda #0
  sta doMacroN
  rts
skip1:
  lda temp
  and #31
  sta noise_freq
  inc mframeN
end:
  rts
.endmacro

add_insnois
.endif

.macro cmp16 val1, val2
    lda val1
    sec
    sbc val2
    php
    lda val1+1
    sbc val2+1
    php
    pla
    sta macroIns
    pla
    and #%00000010
    ora #%11111101
    and macroIns
    pha
    plp
.endmacro

doFinePitch:
.if LINEAR_PITCH
  ; note_pitch holds an 8.7 fixed note; add fine pitch and vibrato in
  ; 1/128 semitone units, then convert the result to a DSP pitch.
  lda note_pitch_lo, x
  sta temp
  lda note_pitch_hi, x
  sta temp+1

  lda finepitch, x
  sec
  sbc #$80
  sta temp+2
  bmi fine_neg
  clc
  lda temp
  adc temp+2
  sta temp
  lda temp+1
  adc #0
  sta temp+1
  jmp fine_done
fine_neg:
  clc
  lda temp
  adc temp+2
  sta temp
  lda temp+1
  adc #$ff
  sta temp+1
fine_done:

  lda vibrato_param, x
  beq no_lin_vib
  jsr add_lin_vibrato
no_lin_vib:

  ; clamp to the range covered by the note table (0 to NOTE_MAX+0.992)
  lda temp+1
  bmi lin_clamp_zero
  lda temp
  lsr
  lsr
  lsr
  lsr
  lsr
  lsr
  lsr
  sta temp+2
  lda temp+1
  asl
  ora temp+2
  cmp #NOTE_MAX+2
  bcc lin_coarse_ok
  lda #<((NOTE_MAX+1)*128+127)
  sta temp
  lda #>((NOTE_MAX+1)*128+127)
  sta temp+1
  jmp lin_coarse_ok
lin_clamp_zero:
  lda #0
  sta temp
  sta temp+1
lin_coarse_ok:

  lda temp
  and #$7f
  sta lin_frac
  lda temp
  lsr
  lsr
  lsr
  lsr
  lsr
  lsr
  lsr
  sta temp+2
  lda temp+1
  asl
  ora temp+2
  tay
  jsr gen_note_table_linear
  lda note_table_temp
  sta temp
  lda note_table_temp+1
  sta temp+1
  rts

add_lin_vibrato:
  ; advance the 64-step vibrato phase by the high nibble (rate)
  lda vibrato_param, x
  lsr
  lsr
  lsr
  lsr
  clc
  adc vibrato_phase, x
  and #63
  sta vibrato_phase, x
  tay

  ; signed sine sample, quantized to 16 levels for a compact lookup
  lda lin_vib_sine, y
  sta temp+2
  bmi lin_vib_neg
  jmp lin_vib_abs
lin_vib_neg:
  eor #$ff
  clc
  adc #1
lin_vib_abs:
  lsr
  lsr
  lsr
  sta temp+3
  ; value = (depth * (sineQ*8+4)) >> 4, matching the old table
  lda vibrato_param, x
  and #15
  sta T1
  lda temp+3
  asl
  asl
  asl
  clc
  adc #4
  ldy T1
  mul ya
  lsr
  lsr
  lsr
  lsr
  sta temp+3
  tya
  asl
  asl
  asl
  asl
  ora temp+3
  sta temp+3

  lda temp+2
  bmi lin_vib_sub
  clc
  lda temp
  adc temp+3
  sta temp
  lda temp+1
  adc #0
  sta temp+1
  rts
lin_vib_sub:
  sec
  lda temp
  sbc temp+3
  sta temp
  lda temp+1
  sbc #0
  sta temp+1
  rts
.else
  lda vibrato_param, x
  lsr
  lsr
  lsr
  lsr
  clc
  adc vibrato_phase, x
  and #63
  sta vibrato_phase, x
  tay
  lda vibrato_param, x
  and #$0f
  ora triangle_lookup, y
  tay

  clc
  lda note_pitch_lo, x
  ;adc #($80+$1f)
  ;adc #($80+$40)
  adc #$80
  sta temp
  lda note_pitch_hi, x
  adc #1
  sta temp+1

  sec
  lda temp
  sbc finepitch, x
  sta temp
  bcs :+
  dec temp+1
:
;  bcs skip_pitch
;  lda #0
;  sta temp
;  sta temp+1
;skip_pitch:


.repeat 2
  sec
  lda temp
  sbc tri_vibrato_lookup, y
  sta temp
  bcs :+
  dec temp+1
:
.endrepeat

  rts
.endif

.proc playaddr
.if VIRTUAL_TEMPO
  ; Furnace's virtual tempo: accumulate the fraction on every hardware tick
  ; and run a musical tick whenever it crosses the denominator. Only row
  ; advancement is gated, so effects and macros still run at the timer rate.
  lda tempo_accum
  clc
  adc tempo_num
  sta tempo_accum
  lda tempo_accum+1
  adc #0
  sta tempo_accum+1
tempo_tick_loop:
  lda tempo_accum+1
  bne :+
  lda tempo_accum
  cmp tempo_den
  bcs :+
  jmp skipseq
:
  lda tempo_accum
  sec
  sbc tempo_den
  sta tempo_accum
  lda tempo_accum+1
  sbc #0
  sta tempo_accum+1

  ldx speed_index
  inc tick
  lda tick
  cmp tick_speeds, x
  bcs tempo_advance
  jmp tempo_tick_loop

tempo_advance:
  lda #0
  sta tick
  ; Carry the remainder like Furnace does, but bound it so a fast ratio
  ; cannot eventually wrap the 16-bit accumulator.
  lda tempo_accum+1
  cmp #4
  bcc :+
  lda #3
  sta tempo_accum+1
  lda #$ff
  sta tempo_accum
:
.else
  ldx speed_index
  inc tick
  lda tick
  cmp tick_speeds, x
  bcs :+
  jmp skipseq
:
  lda #0
  sta tick
.endif

advance_tick:


  inc speed_index
  lda speed_index
  cmp speed_count
  bcc :+
  lda #0
  sta speed_index
:
  lda #0
  sta delay_do
  ; advances each channel's pattern data one by one
  .repeat chnum, I
    lda #I
    sta ch
    jsr advance
  .endrepeat

  lda nextpat
  beq skipnextpat
  lda #0
  sta nextpat
  lda jumppat
  beq :+
  lda #0
  sta jumppat
  jmp :++
:
  inc patind
  lda patind
  cmp #order0len
  bne :+
  lda #0 ; #patloop
  sta patind
:
  jsr set_patseq
  ldx #chnum-1
  lda #1
durloop:
    sta dur, x
    dex
    bpl durloop
  jmp advance_tick
skipnextpat:
  lda jumppat
  beq :+
  lda #$ff
  sta nextpat
:


skipseq:

  lda #$ff
  sta delay_do

.if EFFECT_NOTE_DELAY
  ; EDxx delays a row. Replay it from the saved row pointer so it can happen
  ; after later rows without disturbing the channel's main pattern pointer.
  ldx #chnum-1
note_delay_loop:
  stx ch
  lda note_delay, x
  cmp #$ff
  beq note_delay_loop_end
  decx note_delay
  lda note_delay, x
  cmp #0
  beq note_delay_fire
  jmp note_delay_loop_end

note_delay_fire:
  ldx ch
  txa
  asl a
  tay
  lda patseq, y
  sta delay_save_pat
  lda patseq+1, y
  sta delay_save_pat+1
  lda dur, x
  sta delay_save_dur
  lda delay_ptr, y
  sta patseq, y
  lda delay_ptr+1, y
  sta patseq+1, y
  lda #1
  sta dur, x
  lda #$ff
  sta delay_do
  jsr advance
  ldx ch
  txa
  asl a
  tay
  lda delay_save_pat
  sta patseq, y
  lda delay_save_pat+1
  sta patseq+1, y
  lda delay_save_dur
  sta dur, x
  lda #$ff
  sta note_delay, x
note_delay_loop_end:
  ldx ch
  dex
  bpl note_delay_loop
.endif

.if EFFECT_VOLSLIDE
  ; 8.8 fixed-point volume slide: normal, fine and fast speeds all use
  ; the same accumulator, so F3xx/F4xx are simply slower speeds.
  ldx #chnum-1
vol_add_loop:
  lda vol_speed_lo, x
  ora vol_speed_hi, x
  beq vol_add_loop_end
  lda vol_frac, x
  clc
  adc vol_speed_lo, x
  sta vol_frac, x
  lda vol, x
  adc vol_speed_hi, x
  sta temp+2
  lda vol_speed_hi, x
  bmi vol_slide_down
  lda temp+2
  cmp #$80
  bcc vol_slide_store
  lda #$7f
  sta vol, x
  jmp vol_slide_stop
vol_slide_down:
  lda temp+2
  bmi vol_slide_zero
vol_slide_store:
  lda temp+2
  sta vol, x
  jmp vol_add_loop_end
vol_slide_zero:
  lda #0
  sta vol, x
vol_slide_stop:
  lda #0
  sta vol_speed_lo, x
  sta vol_speed_hi, x
  sta vol_frac, x
vol_add_loop_end:
  dex
  bpl vol_add_loop
.endif


  ; ECxx effect implementation
  ldx #chnum-1
note_cut_loop:
  lda cut_dur, x
  cmp #$ff
  beq note_cut_loop_end
  decx cut_dur
  lda cut_dur, x
  beq :+
  jmp note_cut_loop_end
:
  lda #$ff
  sta cut_dur, x
  sta isoff, x
  jsr off_ch

note_cut_loop_end:
  dex
  bpl note_cut_loop
  
  ; Apply per-instrument sample maps.
  ; Descriptor: run count, default sample, then
  ; (first note, last note, sample, signed note delta) per run.
  ldx #0
sm_loop:
  lda sample_mapped, x
  bne :+
  jmp sm_next
:
  stx xt
  lda ins, x
  tax
  lda insPCMIL, x
  sta patzp
  lda insPCMIH, x
  sta patzp+1
  ldx xt

  ldy #0
  ldya patzp
  sta macroIns
  iny
  ldya patzp
  sta macroIns+1

  lda note_n, x
  sta effects_temp+1

  ldy #2
  lda macroIns
  beq sm_default
sm_scan:
  ldya patzp
  cmp effects_temp+1
  beq sm_match_start
  bcs sm_default
  iny
  ldya patzp
  cmp effects_temp+1
  bcs sm_match
  iny
  iny
  iny
  dec macroIns
  bne sm_scan
  jmp sm_default

sm_match_start:
  iny
sm_match:
  iny
  ldya patzp
  sta cursamp, x
  iny
  ldya patzp
  sta sample_delta, x
  cmp #$80
  bcs sm_delta_neg
  clc
  adc effects_temp+1
  bcs sm_high
  jmp sm_clamp
sm_delta_neg:
  ; delta is a signed byte: subtract its magnitude without wrapping notes
  ; above 127 into the negative branch.
  eor #$ff
  clc
  adc #1
  sta temp+4
  lda effects_temp+1
  sec
  sbc temp+4
  bcs sm_clamp
  lda #0
  jmp sm_clamp
sm_high:
  lda #NOTE_MAX
sm_clamp:
  jsr clamp_note
sm_store:
  sta note_n, x
  jmp sm_done

sm_default:
  lda #0
  sta sample_delta, x
  lda macroIns+1
  sta cursamp, x

sm_done:
  lda #0
  sta sample_mapped, x
sm_next:
  inx
  cpx #chnum
  beq :+
  jmp sm_loop
:
.if LEGATO_EFFECT
  ; delayed legato (E6xy/E8xy/E9xy): transpose after the delay expires
  ldx #chnum-1
legato_tick_loop:
  lda legato_delay, x
  beq legato_tick_next
  dec a
  sta legato_delay, x
  bne legato_tick_next
  lda legato_amt, x
  beq legato_tick_next
  bmi legato_down
  lda note_n, x
  clc
  adc legato_amt, x
  bcs legato_high
  jmp legato_apply
legato_high:
  lda #NOTE_MAX
  jmp legato_apply
legato_down:
  eor #$ff
  clc
  adc #1
  sta temp+4
  lda note_n, x
  sec
  sbc temp+4
  bcs legato_apply
  lda #0
legato_apply:
  jsr clamp_note
  sta note_n, x
legato_tick_next:
  dex
  bpl legato_tick_loop
.endif

  ; pre-pitch-slide code
  ldx #chnum-1
relslide_loop:
  lda didporta, x
  and #$80
  beq slide_skip
  lda didporta, x
  and #$7f
  sta didporta, x
  lda note_dest, x
  sta macroIns
  lda slide_amt_sign, x
  beq positive_slide2
  lda note_n, x
  clc
  adc macroIns
  jsr clamp_note
  sta note_dest, x
  jmp slide_skip
positive_slide2:
  lda note_n, x
  sec
  sbc macroIns
  bcs :+
  lda #0
:
  jsr clamp_note
  sta note_dest, x
slide_skip:
  dex
  bpl relslide_loop

  ; now let's do the actual pitch sliding

.if LINEAR_PITCH
  ; Linear mode keeps slide_buffer as an 8.7 fixed-point note offset
  ; (128 units per semitone) and compares fixed notes directly.
  ldx #chnum-1
slide_loop:
  lda slide_amt, x
  bne :+
  jmp slide_loop2
:
  lda slide_amt_sign, x
  bne positive_slide
  jsr sub_pitch
  jmp check_slide
positive_slide:
  jsr add_pitch
check_slide:
  ; temp = (note_n << 7) + slide_buffer
  lda note_n, x
  lsr a
  sta temp+1
  lda note_n, x
  and #1
  beq :+
  lda #$80
  :
  sta temp
  clc
  lda temp
  adc slide_buffer_lo, x
  sta temp
  lda temp+1
  adc slide_buffer_hi, x
  sta temp+1

  ; patzp = note_dest << 7
  lda note_dest, x
  lsr a
  sta patzp+1
  lda note_dest, x
  and #1
  beq :+
  lda #$80
  :
  sta patzp

  ; compare current fixed note against target
  lda temp+1
  bmi slide_lt
  cmp patzp+1
  bcc slide_lt
  bne slide_gt
  lda temp
  cmp patzp
  bcc slide_lt
  beq finish_slide

slide_gt:
  lda slide_amt_sign, x
  bne finish_slide
  jmp slide_loop2
slide_lt:
  lda slide_amt_sign, x
  beq finish_slide
  jmp slide_loop2

finish_slide:
  lda note_dest, x
  sta note_n, x
  lda #0
  sta slide_buffer_lo, x
  sta slide_buffer_hi, x
  sta slide_amt, x
  sta slide_amt_sign, x
  sta do_port, x
  jmp slide_loop2
slide_loop2:
  dex
  bmi slide_loopt
  jmp slide_loop
slide_loopt:

.else
  ldx #chnum-1
slide_loop:
  lda slide_amt, x
  bne :+
  jmp slide_loop2
:
  lda slide_amt_sign, x
  bne positive_slide
  jsr sub_pitch
  lda note_dest, x
  tay
  jsr gen_note_table
  lda note_table_temp
  sta patzp
  lda note_table_temp+1
  sta patzp+1
  lda note_pitch_lo, x
  sta temp
  lda note_pitch_hi, x
  sta temp+1
  cmp16 patzp, temp
  bcs finish_slide
  jmp slide_loop2
positive_slide:
  jsr add_pitch
  jmp :+
finish_slide:
  lda note_dest, x
  sta note_n, x
  lda #0
  sta slide_buffer_lo, x
  sta slide_buffer_hi, x
  sta slide_amt, x
  sta slide_amt_sign, x
  sta do_port, x
  jmp slide_loop2
:
  lda note_dest, x
  tay
  jsr gen_note_table
  lda note_table_temp
  sta patzp
  lda note_table_temp+1
  sta patzp+1
  lda note_pitch_lo, x
  sta temp
  lda note_pitch_hi, x
  sta temp+1
  cmp16 temp, patzp
  bcc slide_loop2
  jmp finish_slide
slide_loop2:
  dex
  bmi slide_loopt
  jmp slide_loop
slide_loopt:
.endif

  ldx #chnum-1
:
  lda note_tick, x
  cmp #96
  beq note_tick_loop
  incx note_tick
note_tick_loop:
  dex
  bpl :-

  ; macro tiem
  ldx #chnum-1
macro_chan_loop:
  stx ch
.if MACRO_ARP
  jsr insarp
.endif
.if MACRO_VOL
  jsr insvol
.endif
.if MACRO_WAVE
  jsr insduty
.endif
.if MACRO_SPEC
  jsr insspec
.endif
.if MACRO_GAIN
  jsr insgain
.endif
.if PAN_ENABLE
  jsr inspanl
  jsr inspanr
.endif
  dex
  bpl macro_chan_loop
.if WAVE_SYNTH
  jsr ws_synth_tick
.endif
.if MACRO_NOISE
  jsr insnois
.endif

  ; pitch bends go brr
  ldx #chnum-1
.if LINEAR_PITCH
note_loop:
  lda absarp, x
  beq nrel
  lda arp, x
  and #127
  jmp nout
nrel:
  lda note_n, x
  clc
  adc arp, x
nout:
  clc
.if EFFECT_ARP
  jsr add_arpeff
.endif
  jsr clamp_note
  sta note_nums, x

  ; note_pitch = (note << 7) + slide_buffer, as an 8.7 fixed note
  sta temp+2
  lsr a
  sta note_pitch_hi, x
  lda temp+2
  and #1
  beq :+
  lda #$80
  :
  sta note_pitch_lo, x
  clc
  lda note_pitch_lo, x
  adc slide_buffer_lo, x
  sta note_pitch_lo, x
  lda note_pitch_hi, x
  adc slide_buffer_hi, x
  sta note_pitch_hi, x
  dex
  bpl note_loop
.else
note_loop:
  lda absarp, x
  beq nrel
  lda arp, x
  and #127
  jmp nout
nrel:
  lda note_n, x
  clc
  adc arp, x
nout:
  clc
.if EFFECT_ARP
  jsr add_arpeff
.endif
  jsr clamp_note
  sta note_nums, x
  tay
  .if SLIDE_METHOD = 1
  jsr gen_note_table_slide
  lda note_table_temp
  sta note_pitch_lo, x
  lda note_table_temp+1
  sta note_pitch_hi, x
  .else
  jsr gen_note_table
  clc
  lda note_table_temp
  adc slide_buffer_lo, x
  sta note_pitch_lo, x
  lda note_table_temp+1
  adc slide_buffer_hi, x
  sta note_pitch_hi, x
  .endif
  dex
  bpl note_loop
.endif

  ; calculate final volume from volume column and volume macros
  ldx #chnum-1
vol_loop:
  lda volm, x
  tay
  lda vol, x
  mul ya
  tya
  sta volout, x

.if PAN_ENABLE
  stx xt
  tay
  lda panl, x
  mul ya
  ldx #127
  div ya, x
  ldx xt
  sta voloutl, x

  lda volout, x
  tay
  lda panr, x
  mul ya
  ldx #127
  div ya, x
  ldx xt
  sta voloutr, x
.else
  lda volout, x
  sta voloutl, x
  sta voloutr, x
.endif
  dex
  bpl vol_loop

.repeat 8, I
  lda wav_length+I
  tay
.if WAVE_SYNTH
  lda insWSDyn, y
  beq :+
  lda ws_brr_ptrs+0+I*2
  sta wave_dir+I*4+0
  sta wave_dir+I*4+2
  lda ws_brr_ptrs+1+I*2
  sta wave_dir+I*4+1
  sta wave_dir+I*4+3
  jmp :++
:
.endif
  lda insWL, y
  sta temp
  lda insWH, y
  sta temp+1

  ldy #0
  lda duty+I
  asl a
  tay
  lda (<temp), y
  sta wave_dir+I*4+0
  sta wave_dir+I*4+2
  iny
  lda (<temp), y
  sta wave_dir+I*4+1
  sta wave_dir+I*4+3
.if WAVE_SYNTH
:
.endif
.endrepeat

  lda koff_mirror
  cmp #0
  beq :+
  ldx #$5c
  stx DSPADDR
  sta DSPDATA
:


.repeat 8, I
  ldx #I
  jsr doFinePitch
.if PITCH_CLAMP
  jsr clamp_pitch
.endif
  ldx #I<<4
  stx DSPADDR
  lda voloutl+I
  sta DSPDATA  
  inx
  stx DSPADDR
  lda voloutr+I
  sta DSPDATA  
  lda temp
  inx
  stx DSPADDR
  sta DSPDATA  
  lda temp+1
  inx
  stx DSPADDR
  sta DSPDATA  
  inx
  ldy wav_length+I
  lda insM, y
  and #32
  beq :+
  lda #(((wave_dir - sample_dir) / 4) + I)
  stx DSPADDR
  sta DSPDATA  
  jmp :++
:
  lda cursamp+I
  stx DSPADDR
  sta DSPDATA  
:

  lda isoff+I
  bne :+

  ldx #I<<4
  inx
  inx
  inx
  inx
  inx
  lda chE0+I
  stx DSPADDR
  sta DSPDATA
  inx
  lda chE1+I
  stx DSPADDR
  sta DSPDATA
  inx
.if MACRO_GAIN
  ldy wav_length+I
  lda insGL, y
  cmp #$ff
  bne :+
.endif
  lda chE2+I
  stx DSPADDR
  sta DSPDATA
:
.endrepeat

  lda flags
  ora noise_freq
  ldx #$6c
  stx DSPADDR
  sta DSPDATA

  jsr write_noise_mask

.if ECHO_ENABLE
  lda #1
  sta T1
  lda echo_mask
  sta T2
  ldx #0
echo_mask_loop:
  lda special, x
  and #2
  beq echo_mask_next
  lda T2
  ora T1
  sta T2
echo_mask_next:
  asl T1
  inx
  cpx #8
  bne echo_mask_loop
  lda T2
  ldx #$4d
  stx DSPADDR
  sta DSPDATA
.endif

  lda #2
  sta T1
  lda pmod_mask
  sta T2
  ldx #1
pmod_mask_loop:
  lda special, x
  and #4
  beq pmod_mask_next
  lda T2
  ora T1
  sta T2
pmod_mask_next:
  asl T1
  inx
  cpx #8
  bne pmod_mask_loop
  lda T2
  and #%11111110
  ldx #$2d
  stx DSPADDR
  sta DSPDATA

.if SNES_ENV_REL || SNES_ENV_DEC || SNES_ENV_EXP
  jsr flush_rel
.endif

  lda koff_mirror
  cmp #0
  beq :+
  lda #0
  ldx #$5c
  stx DSPADDR
  sta DSPDATA
  sta koff_mirror
:

  lda kon_mirror
  cmp #0
  beq :+
  ldx #$4c
  stx DSPADDR
  sta DSPDATA
  lda #0
  sta kon_mirror
:

  rts
.endproc

set_patseq:
  stx temp+2

  ldx patind

  .repeat chnum, I
    lda .ident(.concat ("order", .sprintf("%d",I), "L")), x
    sta patseq+0+2*I
    lda .ident(.concat ("order", .sprintf("%d",I), "H")), x
    sta patseq+1+2*I
  .endrepeat

.if LOOP_ENABLE
  ldx #chnum-1
  lda #0
:
  sta loop_count, x
  dex
  bpl :-
.endif

  ldx temp+2
  rts

set_patseq_init:
  ldx patind
  .repeat chnum, I
    lda .ident(.concat ("order", .sprintf("%d",I), "L")), x
    sta patseq+0+2*I
    lda .ident(.concat ("order", .sprintf("%d",I), "H")), x
    sta patseq+1+2*I
  .endrepeat
  rts

.if EFFECT_ARP
add_arpeff:
  pha
  incx arpind
  lda arpind, x
  tay
  lda arp_mod, y
  sta arpind, x
  tay
  pla
  cpy #1
  beq arp1
  cpy #2
  beq arp2
  rts

arp1:
  clc
  adc arpeff1, x
  rts

arp2:
  clc
  adc arpeff2, x
  rts

arp_mod:
.byte 0,1,2,0
.endif

.if WAVE_SYNTH
; ---------------------------------------------------------------------------
; Runtime wavetable synthesizer (Furnace DivWaveSynth semantics).
; ---------------------------------------------------------------------------

; Load the selected wave1 raw-scaled table into ws_ptr1,x.
ws_load_wave1:
  lda duty, x
  asl a
  sta temp+2
  lda ins, x
  tay
  lda insWRL, y
  sta temp
  lda insWRH, y
  sta temp+1
  ldy temp+2
  lda (<temp), y
  sta ws_ptr1_lo, x
  iny
  lda (<temp), y
  sta ws_ptr1_hi, x
  rts

; Load the instrument's fixed wave2 table into ws_ptr2,x.
.if WS_USE_WAVE2
ws_load_wave2:
  lda ins, x
  tay
  lda insWSWave2, y
  asl a
  sta temp+2
  lda insWRL, y
  sta temp
  lda insWRH, y
  sta temp+1
  ldy temp+2
  lda (<temp), y
  sta ws_ptr2_lo, x
  iny
  lda (<temp), y
  sta ws_ptr2_hi, x
  rts
.endif

; Copy the raw wave1 table into this channel's output array.
ws_copy_wave1_out:
  lda ws_ptr1_lo, x
  sta ws_p1
  lda ws_ptr1_hi, x
  sta ws_p1+1
  lda ws_outptr_lo, x
  sta ws_outp
  lda ws_outptr_hi, x
  sta ws_outp+1
  lda ws_wl16, x
  sta ws_cnt
  lda #0
  sta ws_oidx
ws_copy_block:
  ldy ws_oidx
  lda (<ws_p1), y
  sta (<ws_outp), y
  inc ws_oidx
  lda ws_oidx
  and #15
  bne ws_copy_block
  dec ws_cnt
  beq ws_copy_block_done
  jmp ws_copy_block
ws_copy_block_done:
  lda #$ff
  sta ws_dirty_lo, x
  sta ws_dirty_hi, x
  rts

; Convert output array to a looping BRR buffer for this channel.
ws_write_brr_ch:
  lda ws_brrptr_lo, x
  sta ws_bp
  lda ws_brrptr_hi, x
  sta ws_bp+1
  lda ws_outptr_lo, x
  sta ws_outp
  lda ws_outptr_hi, x
  sta ws_outp+1
  lda ws_wl16, x
  sta ws_cnt
  lda #0
  sta ws_bidx
  sta ws_oidx
  sta ws_blkidx
ws_brr_block:
  lda ws_blkidx
  cmp #8
  bcs ws_brr_hi
  tay
  lda ws_bit_table, y
  and ws_dirty_lo, x
  beq ws_brr_skip_block
  bra ws_brr_do_block
ws_brr_hi:
  sec
  sbc #8
  tay
  lda ws_bit_table, y
  and ws_dirty_hi, x
  beq ws_brr_skip_block
ws_brr_do_block:
  lda ws_cnt
  cmp #1
  beq ws_brr_last_block
  ldy ws_bidx
  lda #$b0
  sta (<ws_bp), y
ws_brr_last_block:
  inc ws_bidx
  lda #8
  sta ws_tmp+1
ws_brr_pair_loop:
  ldy ws_oidx
  lda (<ws_outp), y
  sec
  sbc #8
  and #15
  asl a
  asl a
  asl a
  asl a
  sta ws_tmp
  inc ws_oidx
  ldy ws_oidx
  lda (<ws_outp), y
  sec
  sbc #8
  and #15
  ora ws_tmp
  ldy ws_bidx
  sta (<ws_bp), y
  inc ws_bidx
  inc ws_oidx
  dec ws_tmp+1
  bne ws_brr_pair_loop
  dec ws_cnt
  beq ws_brr_block_done
  inc ws_blkidx
  jmp ws_brr_block
ws_brr_skip_block:
  lda ws_bidx
  clc
  adc #9
  sta ws_bidx
  lda ws_oidx
  clc
  adc #16
  sta ws_oidx
  inc ws_blkidx
  dec ws_cnt
  beq ws_brr_skip_done
  jmp ws_brr_block
ws_brr_skip_done:
  lda #0
  sta ws_dirty_lo, x
  sta ws_dirty_hi, x
  rts
ws_brr_block_done:
  lda ws_bidx
  sec
  sbc #9
  tay
  lda #$b3
  sta (<ws_bp), y
  lda #0
  sta ws_dirty_lo, x
  sta ws_dirty_hi, x
  rts

; Initialize or preserve synth state for a new note. x=channel, y=instrument.
ws_note_on:
  lda insWSGlobal, y
  beq ws_note_reset
  lda ws_ins, x
  cmp ins, x
  bne ws_note_reset
  rts
ws_note_reset:
  lda #0
  sta ws_pos, x
.if WS_USE_STAGE
  sta ws_stage_lo, x
  sta ws_stage_hi, x
.if WS_EFFECT_PHASEMOD
  lda #$ff
  sta ws_pm_cache_hi, x
.endif
.endif
  lda #0
.if WS_USE_DIR
  sta ws_dir, x
.endif
  sta ws_div, x
  lda ins, x
  sta ws_ins, x
  tay
  lda insWLen, y
  inc a
  sta ws_wl16, x
  asl a
  asl a
  asl a
  asl a
  sta ws_wrap, x
  txa
  asl a
  tay
  lda ws_brr_ptrs+0, y
  sta ws_brrptr_lo, x
  lda ws_brr_ptrs+1, y
  sta ws_brrptr_hi, x
  lda ws_out_ptrs+0, y
  sta ws_outptr_lo, x
  lda ws_out_ptrs+1, y
  sta ws_outptr_hi, x
  lda duty, x
  sta ws_duty_prev, x
  ldx ch
  jsr ws_load_wave1
.if WS_USE_WAVE2
  jsr ws_load_wave2
.endif
  jsr ws_copy_wave1_out
  lda #1
  sta ws_dirty, x
  jsr ws_write_brr_ch
  lda #0
  sta ws_dirty, x
  rts

; One tick of the synth, per active dynamic channel.
ws_synth_tick:
  lda ws_anim_odd
  eor #1
  sta ws_anim_odd
  lda #chnum-1
  sta ch
ws_tick_loop:
  ldx ch
  lda isoff, x
  beq :+
  jmp ws_tick_next
:
  lda ins, x
  tay
  lda insWSDyn, y
  bne :+
  jmp ws_tick_next
:
  lda duty, x
  cmp ws_duty_prev, x
  bne :+
  jmp ws_tick_noduty
:
  sta ws_duty_prev, x
  jsr ws_load_wave1
  lda ins, x
  tay
  lda insWSEffect, y
  cmp #5
  bcs ws_tick_nocopy
  jsr ws_copy_wave1_out
ws_tick_nocopy:
  lda #1
  sta ws_dirty, x
ws_tick_noduty:
  lda ws_div, x
  beq ws_tick_update
  dec a
  sta ws_div, x
  beq ws_tick_update
  jmp ws_tick_next
ws_tick_update:
  jsr ws_effect_update
  ldx ch
  lda #1
  sta ws_dirty, x
  lda ins, x
  tay
  lda insWSRate, y
  sta ws_div, x
ws_tick_next:
  ldx ch
  lda ws_dirty, x
  beq :+
  jsr ws_write_brr_ch
  ldx ch
  lda #0
  sta ws_dirty, x
:
ws_tick_nodirty:
  dec ch
  bmi ws_tick_done
  jmp ws_tick_loop
ws_tick_done:
  rts

; Advance pos and report wrap in carry.
ws_advance_pos:
  lda ws_oidx
  inc a
  and #15
  bne ws_adv_no_mark
  pha
  lda ws_oidx
  inc a
  lsr a
  lsr a
  lsr a
  lsr a
  tay
  cpy #8
  bcs ws_adv_hi
  lda ws_bit_table, y
  ora ws_dirty_lo, x
  sta ws_dirty_lo, x
  bra ws_adv_marked
ws_adv_hi:
  lda ws_bit_table, y
  ora ws_dirty_hi, x
  sta ws_dirty_hi, x
ws_adv_marked:
  pla
ws_adv_no_mark:
  inc ws_oidx
  lda ws_wrap, x
  beq ws_advance_full
  cmp ws_oidx
  beq ws_advance_wrap
  clc
  rts
ws_advance_full:
  lda ws_oidx
  bne ws_advance_nowrap
ws_advance_wrap:
  lda #0
  sta ws_oidx
.if WS_USE_MOD2
  lda #1
  sta ws_wrapflag
.endif
  sec
  rts
ws_advance_nowrap:
  clc
  rts

; A = temp/temp+1 modulo width (ws_wrap,x). Width 256 is stored as 0.
.if WS_USE_MOD_WIDTH
ws_mod_width:
  lda ws_wrap, x
  beq ws_mod_256
  sta T1
  phx
  lda temp
  ldy temp+1
  ldx T1
  div ya, x
  tya
  plx
  sta temp
  lda #0
  sta temp+1
  lda temp
  rts
ws_mod_256:
  lda temp
  rts
.endif

; Set up and run the selected effect for this update.
ws_effect_update:
  lda ws_ptr1_lo, x
  sta ws_p1
  lda ws_ptr1_hi, x
  sta ws_p1+1
.if WS_USE_WAVE2
  lda ws_ptr2_lo, x
  sta ws_p2
  lda ws_ptr2_hi, x
  sta ws_p2+1
.endif
  lda ws_outptr_lo, x
  sta ws_outp
  lda ws_outptr_hi, x
  sta ws_outp+1
  lda ins, x
  tay
  lda insWSSpeed, y
  inc a
  sta ws_cnt
  lda ws_pos, x
  sta ws_oidx
.if WS_USE_MOD2
  lda #0
  sta ws_wrapflag
.endif
  lda insWSEffect, y
.if WS_EFFECT_INVERT
  cmp #1
  bne :+
  jmp ws_eff_invert
:
.endif
.if WS_EFFECT_ADD
  cmp #2
  bne :+
  jmp ws_eff_add
:
.endif
.if WS_EFFECT_SUBTRACT
  cmp #3
  bne :+
  jmp ws_eff_sub
:
.endif
.if WS_EFFECT_AVERAGE
  cmp #4
  bne :+
  jmp ws_eff_average
:
.endif
.if WS_EFFECT_PHASE
  cmp #5
  bne :+
  jmp ws_eff_phase
:
.endif
.if WS_EFFECT_CHORUS
  cmp #6
  bne :+
  jmp ws_eff_chorus
:
.endif
.if WS_EFFECT_WIPE
  cmp #129
  bne :+
  jmp ws_eff_wipe
:
.endif
.if WS_EFFECT_FADE
  cmp #130
  bne :+
  jmp ws_eff_fade
:
.endif
.if WS_EFFECT_PING
  cmp #131
  bne :+
  jmp ws_eff_pingpong
:
.endif
.if WS_EFFECT_OVERLAY
  cmp #132
  bne :+
  jmp ws_eff_overlay
:
.endif
.if WS_EFFECT_NEG_OVERLAY
  cmp #133
  bne :+
  jmp ws_eff_negoverlay
:
.endif
.if WS_EFFECT_SLIDE
  cmp #134
  bne :+
  jmp ws_eff_slide
:
.endif
.if WS_EFFECT_MIX
  cmp #135
  bne :+
  jmp ws_eff_mix
:
.endif
.if WS_EFFECT_PHASEMOD
  cmp #136
  bne :+
  jmp ws_eff_phasemod
:
.endif
  jmp ws_effect_done

ws_effect_done:
  lda ws_oidx
  sta ws_pos, x
  rts

.if WS_EFFECT_INVERT
ws_eff_invert:
ws_eff_invert_loop:
  ldy ws_oidx
  lda (<ws_outp), y
  eor #$0f
  sta (<ws_outp), y
  jsr ws_advance_pos
  dec ws_cnt
  beq ws_eff_invert_loop_done
  jmp ws_eff_invert_loop
ws_eff_invert_loop_done:
  jmp ws_effect_done

.endif

.if WS_EFFECT_ADD
ws_eff_add:
  lda ins, x
  tay
  lda insWSP1, y
  cmp #16
  bcc :+
  lda #15
:
  sta temp+4
ws_eff_add_loop:
  ldy ws_oidx
  lda (<ws_outp), y
  clc
  adc temp+4
  cmp #16
  bcc :+
  sec
  sbc #15
:
  sta (<ws_outp), y
  jsr ws_advance_pos
  dec ws_cnt
  beq ws_eff_add_loop_done
  jmp ws_eff_add_loop
ws_eff_add_loop_done:
  jmp ws_effect_done

.endif

.if WS_EFFECT_SUBTRACT
ws_eff_sub:
  lda ins, x
  tay
  lda insWSP1, y
  cmp #16
  bcc :+
  lda #15
:
  sta temp+4
ws_eff_sub_loop:
  ldy ws_oidx
  lda (<ws_outp), y
  sec
  sbc temp+4
  bcs :+
  clc
  adc #15
:
  sta (<ws_outp), y
  jsr ws_advance_pos
  dec ws_cnt
  beq ws_eff_sub_loop_done
  jmp ws_eff_sub_loop
ws_eff_sub_loop_done:
  jmp ws_effect_done

.endif

.if WS_EFFECT_AVERAGE
ws_eff_average:
  lda ins, x
  tay
  lda insWSP1, y
  sta ws_tmp
ws_eff_average_loop:
  ldy ws_oidx
  lda (<ws_outp), y
  sta temp
  lda ws_oidx
  inc a
  sta temp+1
  lda ws_wrap, x
  beq ws_eff_average_have_next
  cmp temp+1
  bne ws_eff_average_have_next
  lda #0
  sta temp+1
ws_eff_average_have_next:
  ldy temp+1
  lda (<ws_outp), y
  sec
  sbc temp
  sta temp+2
  bmi ws_eff_average_neg
  lda temp+2
  tay
  lda ws_tmp
  mul ya
  cmp #128
  bcc :+
  iny
:
  tya
  clc
  adc temp
  jmp ws_eff_average_store
ws_eff_average_neg:
  lda temp+2
  eor #$ff
  inc a
  tay
  lda ws_tmp
  mul ya
  cmp #129
  bcc :+
  iny
:
  tya
  sta temp+3
  lda temp
  sec
  sbc temp+3
  bcs ws_eff_average_store
  lda #0
ws_eff_average_store:
  cmp #16
  bcc :+
  lda #15
:
  ldy ws_oidx
  sta (<ws_outp), y
  jsr ws_advance_pos
  dec ws_cnt
  beq ws_eff_average_loop_done
  jmp ws_eff_average_loop
ws_eff_average_loop_done:
  jmp ws_effect_done

.endif

.if WS_EFFECT_PHASE
ws_eff_phase:
  lda ws_stage_lo, x
  sta ws_stage_tmp
  lda ws_stage_hi, x
  sta ws_stage_tmp+1
ws_eff_phase_loop:
  lda ws_stage_tmp
  clc
  adc ws_oidx
  sta temp
  lda ws_stage_tmp+1
  adc #0
  sta temp+1
  jsr ws_mod_width
  sta temp+2
  ldy temp+2
  lda (<ws_p1), y
  ldy ws_oidx
  sta (<ws_outp), y
  jsr ws_advance_pos
  bcc ws_eff_phase_nowrap
  lda ws_stage_tmp
  clc
  adc #1
  sta temp
  lda ws_stage_tmp+1
  adc #0
  sta temp+1
  jsr ws_mod_width
  sta ws_stage_tmp
  lda #0
  sta ws_stage_tmp+1
ws_eff_phase_nowrap:
  dec ws_cnt
  beq ws_eff_phase_loop_done
  jmp ws_eff_phase_loop
ws_eff_phase_loop_done:
  lda ws_stage_tmp
  sta ws_stage_lo, x
  lda ws_stage_tmp+1
  sta ws_stage_hi, x
  jmp ws_effect_done

.endif

.if WS_EFFECT_CHORUS
ws_eff_chorus:
  lda ws_stage_lo, x
  sta ws_stage_tmp
  lda ws_stage_hi, x
  sta ws_stage_tmp+1
  lda ins, x
  tay
  lda insWSP1, y
  sta ws_tmp
ws_eff_chorus_loop:
  lda ws_stage_tmp
  clc
  adc ws_oidx
  sta temp
  lda ws_stage_tmp+1
  adc #0
  sta temp+1
  jsr ws_mod_width
  sta temp+2
  ldy ws_oidx
  lda (<ws_p1), y
  sta temp+3
  ldy temp+2
  lda (<ws_p1), y
  clc
  adc temp+3
  lsr a
  ldy ws_oidx
  sta (<ws_outp), y
  jsr ws_advance_pos
  bcc ws_eff_chorus_nowrap
  lda ws_stage_tmp
  clc
  adc ws_tmp
  sta temp
  lda ws_stage_tmp+1
  adc #0
  sta temp+1
  jsr ws_mod_width
  sta ws_stage_tmp
  lda #0
  sta ws_stage_tmp+1
ws_eff_chorus_nowrap:
  dec ws_cnt
  beq ws_eff_chorus_loop_done
  jmp ws_eff_chorus_loop
ws_eff_chorus_loop_done:
  lda ws_stage_tmp
  sta ws_stage_lo, x
  lda ws_stage_tmp+1
  sta ws_stage_hi, x
  jmp ws_effect_done

.endif

.if WS_EFFECT_FADE
ws_eff_fade:
  lda ws_anim_odd
  bne :+
  jmp ws_effect_done
:
  lda ws_cnt
  cmp #2
  bcc ws_eff_fade_ok
  lda #2
  sta ws_cnt
ws_eff_fade_ok:
  lda ins, x
  tay
  lda insWSP1, y
  sta ws_tmp
  lda ws_stage_lo, x
  sta ws_stage_tmp
  lda ws_stage_hi, x
  sta ws_stage_tmp+1
ws_eff_fade_loop:
  ldy ws_oidx
  lda (<ws_p1), y
  sta temp+4
  lda (<ws_p2), y
  sec
  sbc temp+4
  sta temp+3
  bmi ws_eff_fade_neg
  lda #0
  sta temp+2
  lda temp+3
  jmp ws_eff_fade_mul
ws_eff_fade_neg:
  lda #1
  sta temp+2
  lda temp+3
  eor #$ff
  inc a
ws_eff_fade_mul:
  sta temp+3
  tay
  lda ws_stage_tmp
  mul ya
  sta temp
  sty temp+1
  lda ws_stage_tmp+1
  tay
  lda temp+3
  mul ya
  clc
  adc temp+1
  sta temp+1
  lda temp+2
  beq ws_eff_fade_shift
  lda temp
  clc
  adc #$ff
  sta temp
  lda temp+1
  adc #1
  sta temp+1
ws_eff_fade_shift:
  .repeat 9
    lsr temp+1
    ror temp
  .endrepeat
  lda temp+2
  bne ws_eff_fade_sub
  lda temp+4
  clc
  adc temp
  jmp ws_eff_fade_clamp
ws_eff_fade_sub:
  lda temp+4
  sec
  sbc temp
  bcs ws_eff_fade_clamp
  lda #0
ws_eff_fade_clamp:
  cmp #16
  bcc :+
  lda #15
:
  ldy ws_oidx
  sta (<ws_outp), y
  jsr ws_advance_pos
  bcc ws_eff_fade_nowrap
  lda ws_stage_tmp
  clc
  adc ws_tmp
  sta temp
  lda ws_stage_tmp+1
  adc #0
  sta temp+1
  lda temp
  clc
  adc #1
  sta ws_stage_tmp
  lda temp+1
  adc #0
  sta ws_stage_tmp+1
  lda ws_stage_tmp+1
  cmp #2
  bcc ws_eff_fade_nowrap
  bne ws_eff_fade_clamp512
  lda ws_stage_tmp
  beq ws_eff_fade_nowrap
ws_eff_fade_clamp512:
  lda #0
  sta ws_stage_tmp
  lda #2
  sta ws_stage_tmp+1
ws_eff_fade_nowrap:
  dec ws_cnt
  beq ws_eff_fade_loop_done
  jmp ws_eff_fade_loop
ws_eff_fade_loop_done:
  lda ws_stage_tmp
  sta ws_stage_lo, x
  lda ws_stage_tmp+1
  sta ws_stage_hi, x
  jmp ws_effect_done

.endif

.if WS_EFFECT_PING
ws_eff_pingpong:
  lda ws_stage_lo, x
  sta ws_stage_tmp
  lda ws_stage_hi, x
  sta ws_stage_tmp+1
ws_eff_ping_loop:
  ldy ws_oidx
  lda (<ws_p1), y
  sta temp+4
  lda (<ws_p2), y
  sec
  sbc temp+4
  sta temp+3
  bmi ws_eff_ping_neg
  lda #0
  sta temp+2
  lda temp+3
  jmp ws_eff_ping_mul
ws_eff_ping_neg:
  lda #1
  sta temp+2
  lda temp+3
  eor #$ff
  inc a
ws_eff_ping_mul:
  sta temp+3
  tay
  lda ws_stage_tmp
  mul ya
  sta temp
  sty temp+1
  lda ws_stage_tmp+1
  beq ws_eff_ping_nohigh
  tay
  lda temp+3
  mul ya
  clc
  adc temp+1
  sta temp+1
ws_eff_ping_nohigh:
  lda temp+2
  beq ws_eff_ping_posdelta
  lda temp
  beq :+
  inc temp+1
:
  lda temp+4
  sec
  sbc temp+1
  jmp ws_eff_ping_clamp
ws_eff_ping_posdelta:
  lda temp+4
  clc
  adc temp+1
ws_eff_ping_clamp:
  cmp #16
  bcc :+
  lda #15
:
  ldy ws_oidx
  sta (<ws_outp), y
  jsr ws_advance_pos
  bcs ws_eff_ping_do_wrap
  jmp ws_eff_ping_nowrap
ws_eff_ping_do_wrap:
  lda ws_dir, x
  beq ws_eff_ping_up
  lda ins, x
  tay
  lda insWSP1, y
  sta temp+3
  lda ws_stage_tmp
  sec
  sbc temp+3
  sta ws_stage_tmp
  lda ws_stage_tmp+1
  sbc #0
  sta ws_stage_tmp+1
  lda ws_stage_tmp
  sec
  sbc #1
  sta ws_stage_tmp
  lda ws_stage_tmp+1
  sbc #0
  sta ws_stage_tmp+1
  bcc ws_eff_ping_zero
  lda ws_stage_tmp
  ora ws_stage_tmp+1
  beq ws_eff_ping_zero
  jmp ws_eff_ping_nowrap
ws_eff_ping_zero:
  lda #0
  sta ws_stage_tmp
  sta ws_stage_tmp+1
  sta ws_dir, x
  jmp ws_eff_ping_nowrap
ws_eff_ping_up:
  lda ins, x
  tay
  lda insWSP1, y
  sta temp+3
  lda ws_stage_tmp
  clc
  adc temp+3
  sta ws_stage_tmp
  lda ws_stage_tmp+1
  adc #0
  sta ws_stage_tmp+1
  lda ws_stage_tmp
  clc
  adc #1
  sta ws_stage_tmp
  lda ws_stage_tmp+1
  adc #0
  sta ws_stage_tmp+1
  lda ws_stage_tmp+1
  beq ws_eff_ping_nowrap
  lda #0
  sta ws_stage_tmp
  lda #1
  sta ws_stage_tmp+1
  sta ws_dir, x
ws_eff_ping_nowrap:
  dec ws_cnt
  beq ws_eff_ping_loop_done
  jmp ws_eff_ping_loop
ws_eff_ping_loop_done:
  lda ws_stage_tmp
  sta ws_stage_lo, x
  lda ws_stage_tmp+1
  sta ws_stage_hi, x
  jmp ws_effect_done

.endif

.if WS_EFFECT_WIPE
ws_eff_wipe:
ws_eff_wipe_loop:
  lda ws_stage_lo, x
  and #1
  beq ws_eff_wipe_w1
  ldy ws_oidx
  lda (<ws_p2), y
  jmp ws_eff_wipe_store
ws_eff_wipe_w1:
  ldy ws_oidx
  lda (<ws_p1), y
ws_eff_wipe_store:
  ldy ws_oidx
  sta (<ws_outp), y
  jsr ws_advance_pos
  bcc ws_eff_wipe_nowrap
  lda ws_stage_lo, x
  eor #1
  sta ws_stage_lo, x
ws_eff_wipe_nowrap:
  dec ws_cnt
  beq ws_eff_wipe_loop_done
  jmp ws_eff_wipe_loop
ws_eff_wipe_loop_done:
  jmp ws_effect_done

.endif

.if WS_EFFECT_MIX
ws_eff_mix:
  lda ws_stage_lo, x
  sta ws_stage_tmp
  lda ws_stage_hi, x
  sta ws_stage_tmp+1
  lda ins, x
  tay
  lda insWSP1, y
  sta ws_tmp
ws_eff_mix_loop:
  lda ws_stage_tmp
  clc
  adc ws_oidx
  sta temp
  lda ws_stage_tmp+1
  adc #0
  sta temp+1
  jsr ws_mod_width
  sta temp+2
  ldy ws_oidx
  lda (<ws_p1), y
  sta temp+3
  ldy temp+2
  lda (<ws_p2), y
  clc
  adc temp+3
  lsr a
  ldy ws_oidx
  sta (<ws_outp), y
  jsr ws_advance_pos
  bcs :+
  jmp ws_eff_mix_nowrap
:
  lda ws_stage_tmp
  clc
  adc ws_tmp
  sta temp
  lda ws_stage_tmp+1
  adc #0
  sta temp+1
  jsr ws_mod_width
  sta ws_stage_tmp
  lda #0
  sta ws_stage_tmp+1
ws_eff_mix_nowrap:
  dec ws_cnt
  beq ws_eff_mix_loop_done
  jmp ws_eff_mix_loop
ws_eff_mix_loop_done:
  lda ws_stage_tmp
  sta ws_stage_lo, x
  lda ws_stage_tmp+1
  sta ws_stage_hi, x
  jmp ws_effect_done

.endif

.if WS_EFFECT_PHASEMOD
; Build the 16-entry phase-mod shift table for the current stage. The
; per-position path then only needs one multiply-free lookup.
ws_pm_build:
  lda ws_tmp+1
  sec
  sbc ws_stage_tmp
  sta ws_pm_factor
  lda #0
  sta ws_pm_v
ws_pm_build_loop:
  lda ws_pm_v
  tay
  lda ws_pm_factor
  mul ya
  sta T2
  sty T2+1
  lda ws_wl16, x
  tay
  lda T2
  mul ya
  sta PRODUCT
  sty PRODUCT+1
  lda ws_wl16, x
  tay
  lda T2+1
  mul ya
  clc
  adc PRODUCT+1
  sta PRODUCT+1
  .repeat 6
    lsr PRODUCT+1
    ror PRODUCT
  .endrepeat
  lda PRODUCT
  sta temp
  lda PRODUCT+1
  sta temp+1
  jsr ws_mod_width
  ldy ws_pm_v
  sta ws_pm_mod, y
  inc ws_pm_v
  lda ws_pm_v
  cmp #16
  bne ws_pm_build_loop
  rts

ws_eff_phasemod:
  lda ws_anim_odd
  bne :+
  jmp ws_effect_done
:
  lda ins, x
  tay
  lda insWSP1, y
  sta ws_tmp
  lda insWSP2, y
  sta ws_tmp+1
  lda ws_stage_lo, x
  sta ws_stage_tmp
  lda ws_stage_hi, x
  sta ws_stage_tmp+1
  lda ws_cnt
  cmp #2
  bcc ws_eff_pm_ok
  lda #2
  sta ws_cnt
ws_eff_pm_ok:
  lda ws_oidx
  lsr a
  lsr a
  lsr a
  lsr a
  tay
  cpy #8
  bcs ws_eff_pm_markhi
  lda ws_bit_table, y
  ora ws_dirty_lo, x
  sta ws_dirty_lo, x
  bra ws_eff_pm_marked
ws_eff_pm_markhi:
  lda ws_bit_table, y
  ora ws_dirty_hi, x
  sta ws_dirty_hi, x
ws_eff_pm_marked:
  lda ws_stage_lo, x
  cmp ws_pm_cache_lo, x
  bne ws_eff_pm_rebuild
  lda ws_stage_hi, x
  cmp ws_pm_cache_hi, x
  beq ws_eff_phasemod_loop
ws_eff_pm_rebuild:
  jsr ws_pm_build
  lda ws_stage_lo, x
  sta ws_pm_cache_lo, x
  lda ws_stage_hi, x
  sta ws_pm_cache_hi, x
ws_eff_phasemod_loop:
  ldy ws_oidx
  lda (<ws_p2), y
  tay
  lda ws_pm_mod, y
  clc
  adc ws_oidx
  sta temp
  lda #0
  adc #0
  sta temp+1
  lda ws_wrap, x
  beq ws_eff_phasemod_mod256
  lda temp+1
  bne ws_eff_phasemod_sub
  lda temp
  cmp ws_wrap, x
  bcc ws_eff_phasemod_index
ws_eff_phasemod_sub:
  lda temp
  sec
  sbc ws_wrap, x
  sta temp
  lda temp+1
  sbc #0
  sta temp+1
  jmp ws_eff_phasemod_index
ws_eff_phasemod_index:
  lda temp
  tay
  bra ws_eff_phasemod_read
ws_eff_phasemod_mod256:
  lda temp
  tay
ws_eff_phasemod_read:
  lda (<ws_p1), y
  ldy ws_oidx
  sta (<ws_outp), y
  jsr ws_advance_pos
  bcs :+
  jmp ws_eff_phasemod_nowrap
:
  lda ws_stage_tmp
  clc
  adc ws_tmp
  sta temp
  lda ws_stage_tmp+1
  adc #0
  sta temp+1
  lda temp+1
  bne ws_eff_phasemod_clamp
  lda temp
  cmp ws_tmp+1
  bcc ws_eff_phasemod_store
ws_eff_phasemod_clamp:
  lda ws_tmp+1
  sta temp
  lda #0
  sta temp+1
ws_eff_phasemod_store:
  lda temp
  sta ws_stage_tmp
  lda temp+1
  sta ws_stage_tmp+1
  lda #$ff
  sta ws_pm_cache_hi, x
ws_eff_phasemod_nowrap:
  dec ws_cnt
  beq ws_eff_phasemod_loop_done
  jmp ws_eff_phasemod_loop
ws_eff_phasemod_loop_done:
  lda ws_stage_tmp
  sta ws_stage_lo, x
  lda ws_stage_tmp+1
  sta ws_stage_hi, x
  jmp ws_effect_done

.endif

.if WS_EFFECT_SLIDE
ws_eff_slide:
  lda ws_wl16, x
  sta ws_tmp
  lda #0
  sta ws_tmp+1
  asl ws_tmp
  rol ws_tmp+1
  asl ws_tmp
  rol ws_tmp+1
  asl ws_tmp
  rol ws_tmp+1
  asl ws_tmp
  rol ws_tmp+1
  asl ws_tmp
  rol ws_tmp+1
  lda ws_stage_lo, x
  sta ws_stage_tmp
  lda ws_stage_hi, x
  sta ws_stage_tmp+1
ws_eff_slide_loop:
  lda ws_stage_tmp
  clc
  adc ws_oidx
  sta temp
  lda ws_stage_tmp+1
  adc #0
  sta temp+1
  jsr ws_mod_2width
  lda ws_wl16, x
  sta T1
  lda #0
  sta T2
  asl T1
  rol T2
  asl T1
  rol T2
  asl T1
  rol T2
  asl T1
  rol T2
  lda temp+1
  cmp T2
  bcc ws_eff_slide_wave1
  bne ws_eff_slide_wave2
  lda temp
  cmp T1
  bcc ws_eff_slide_wave1
ws_eff_slide_wave2:
  lda temp
  sec
  sbc T1
  sta temp
  lda temp+1
  sbc T2
  sta temp+1
  ldy temp
  lda (<ws_p2), y
  jmp ws_eff_slide_store
ws_eff_slide_wave1:
  ldy temp
  lda (<ws_p1), y
ws_eff_slide_store:
  ldy ws_oidx
  sta (<ws_outp), y
  jsr ws_advance_pos
  lda ws_wrapflag
  bne ws_eff_slide_do_stage
  jmp ws_eff_slide_nowrap
ws_eff_slide_do_stage:
  lda #0
  sta ws_wrapflag
  lda ws_stage_lo, x
  clc
  adc #1
  sta temp
  lda ws_stage_hi, x
  adc #0
  sta temp+1
  lda ws_wl16, x
  sta T1
  lda #0
  sta T2
  asl T1
  rol T2
  asl T1
  rol T2
  asl T1
  rol T2
  asl T1
  rol T2
  asl T1
  rol T2
  lda temp+1
  cmp T2
  bcc ws_eff_slide_store_stage
  bne ws_eff_slide_zero
  lda temp
  cmp T1
  bcc ws_eff_slide_store_stage
ws_eff_slide_zero:
  lda #0
  sta temp
  sta temp+1
ws_eff_slide_store_stage:
  lda temp
  sta ws_stage_tmp
  sta ws_stage_lo, x
  lda temp+1
  sta ws_stage_tmp+1
  sta ws_stage_hi, x
ws_eff_slide_nowrap:
  dec ws_cnt
  beq ws_eff_slide_loop_done
  jmp ws_eff_slide_loop
ws_eff_slide_loop_done:
  lda ws_stage_tmp
  sta ws_stage_lo, x
  lda ws_stage_tmp+1
  sta ws_stage_hi, x
  jmp ws_effect_done

.endif

.if WS_USE_MOD2
ws_mod_2width:
  lda temp+1
  cmp ws_tmp+1
  bcc ws_mod_2width_done
  bne ws_mod_2width_sub
  lda temp
  cmp ws_tmp
  bcc ws_mod_2width_done
ws_mod_2width_sub:
  lda temp
  sec
  sbc ws_tmp
  sta temp
  lda temp+1
  sbc ws_tmp+1
  sta temp+1
  jmp ws_mod_2width
ws_mod_2width_done:
  rts
.endif

.if WS_EFFECT_OVERLAY
ws_eff_overlay:
ws_eff_overlay_loop:
  ldy ws_oidx
  lda (<ws_p2), y
  sta ws_tmp
  lda (<ws_outp), y
  clc
  adc ws_tmp
  cmp #16
  bcc :+
  sec
  sbc #15
:
  sta (<ws_outp), y
  jsr ws_advance_pos
  dec ws_cnt
  beq ws_eff_overlay_loop_done
  jmp ws_eff_overlay_loop
ws_eff_overlay_loop_done:
  jmp ws_effect_done

.endif

.if WS_EFFECT_NEG_OVERLAY
ws_eff_negoverlay:
ws_eff_negoverlay_loop:
  ldy ws_oidx
  lda (<ws_p2), y
  sta ws_tmp
  lda (<ws_outp), y
  sec
  sbc ws_tmp
  bcs :+
  clc
  adc #15
:
  sta (<ws_outp), y
  jsr ws_advance_pos
  dec ws_cnt
  beq ws_eff_negoverlay_loop_done
  jmp ws_eff_negoverlay_loop
ws_eff_negoverlay_loop_done:
  jmp ws_effect_done
.endif
.endif

clamp_note:
  cmp #NOTE_MAX
  bcc :+
  lda #NOTE_MAX
:
  rts

.if PITCH_CLAMP
; Furnace caps the SNES pitch register at $3FFF. Without this, a high
; note wraps the high byte and the DSP uses the wrong (default-ish) pitch.
clamp_pitch:
  lda temp+1
  cmp #$40
  bcc :+
  lda #$3f
  sta temp+1
  lda #$ff
  sta temp
:
  rts
.endif

note_table_lo:
    .incbin "note_lo.bin"
note_table_hi:
    .incbin "note_hi.bin"

.if (!LINEAR_PITCH) .and (SLIDE_METHOD = 1)
gen_note_table_slide:
    sty PRODUCT+4
    stx PRODUCT+5
    pha

    lda slide_buffer_lo, x
    sta T2
    lda slide_buffer_hi, x
    sta T2+1

    lda T2+1
    asl
    ror T2+1
    ror T2

    lda T2+1
    asl
    ror T2+1
    ror T2

    lda T2+1
    asl
    ror T2+1
    ror T2

    lda note_table_lo, y
    clc
    adc T2
    sta T2
    lda note_table_hi, y
    adc T2+1
    sta T2+1

    lda wav_length, x
    tay
    lda insM, y
    and #32
    beq :+
    lda insWLen, y
    tay
    lda insWAVRL, y
    sta T1
    lda insWAVRH, y
    sta T1+1
    jmp :++
:
    lda cursamp, x
    tax
    lda insPCMRL, x
    sta T1
    lda insPCMRH, x
    sta T1+1
:
    jsr multiply_16bit_unsigned
    ldx PRODUCT+5   
;    lda T1
;    sta $160, x
;    lda T1+1
;    sta $170, x
;.repeat 4, I
;    lda PRODUCT+I
;    sta $100+I*16, x
;.endrepeat

    lda PRODUCT+1
    sta note_table_temp
    lda PRODUCT+2
    sta note_table_temp+1
    pla
    ldy PRODUCT+4
    rts

.endif

.if !LINEAR_PITCH
gen_note_table:
    sty PRODUCT+4
    stx PRODUCT+5
    pha
    lda note_table_lo, y
    sta T2
    lda note_table_hi, y
    sta T2+1

    lda wav_length, x
    tay
    lda insM, y
    and #32
    beq :+
    lda insWLen, y
    tay
    lda insWAVRL, y
    sta T1
    lda insWAVRH, y
    sta T1+1
    jmp :++
:
    lda cursamp, x
    tax
    lda insPCMRL, x
    sta T1
    lda insPCMRH, x
    sta T1+1
:
    jsr multiply_16bit_unsigned
    ldx PRODUCT+5   
;    lda T1
;    sta $160, x
;    lda T1+1
;    sta $170, x
;.repeat 4, I
;    lda PRODUCT+I
;    sta $100+I*16, x
;.endrepeat

    lda PRODUCT+1
    sta note_table_temp
    lda PRODUCT+2
    sta note_table_temp+1
    pla
    ldy PRODUCT+4
    rts
.endif

.if LINEAR_PITCH
gen_note_table_linear:
    sty PRODUCT+4
    stx PRODUCT+5
    pha

    ; T2 = note_table[Y]
    lda note_table_lo, y
    sta T2
    lda note_table_hi, y
    sta T2+1

    ; diff = note_table[Y+1] - note_table[Y]
    iny
    lda note_table_lo, y
    sec
    sbc T2
    sta T1
    lda note_table_hi, y
    sbc T2+1
    sta T1+1

    ; T2 += (diff * lin_frac) >> 7
    lda T1
    ldy lin_frac
    mul ya
    sta T1
    sty T1+1

    lda T1
    lsr
    lsr
    lsr
    lsr
    lsr
    lsr
    lsr
    sta T1
    lda T1+1
    asl
    ora T1
    sta T1
    lda #0
    sta T1+1

    clc
    lda T2
    adc T1
    sta T2
    lda T2+1
    adc T1+1
    sta T2+1

    ; scale the interpolated frequency by the sample's C-4 rate
    lda wav_length, x
    tay
    lda insM, y
    and #32
    beq :+
    lda insWLen, y
    tay
    lda insWAVRL, y
    sta T1
    lda insWAVRH, y
    sta T1+1
    jmp :++
:
    lda cursamp, x
    tax
    lda insPCMRL, x
    sta T1
    lda insPCMRH, x
    sta T1+1
:
    jsr multiply_16bit_unsigned
    ldx PRODUCT+5
    lda PRODUCT+1
    sta note_table_temp
    lda PRODUCT+2
    sta note_table_temp+1
    pla
    ldy PRODUCT+4
    rts
.endif



.if !LINEAR_PITCH
triangle_lookup:
  .repeat 64, I
    .if (I+0)&32
      .byte ((32-(((I+0)&63)-32)-1)>>1)<<4
    .else
      .byte (((I+0)&63)>>1)<<4
    .endif
  .endrepeat

tri_vibrato_lookup:
  .repeat 16, J
    .repeat 16, I
      ;.byte ((I*((J>>1)-15)*2)/15)+$1f
      .byte ((I*((J<<1)-15)*4)/20)+$80
    .endrepeat
  .endrepeat
.endif

.if LINEAR_PITCH
lin_vib_sine:
  .byte 0, 12, 25, 37, 49, 60, 71, 81, 90, 98, 106, 112, 117, 122, 125, 126
  .byte 127, 126, 125, 122, 117, 112, 106, 98, 90, 81, 71, 60, 49, 37, 25, 12
  .byte 0, 244, 231, 219, 207, 196, 185, 175, 166, 158, 150, 144, 139, 134, 131, 130
  .byte 129, 130, 131, 134, 139, 144, 150, 158, 166, 175, 185, 196, 207, 219, 231, 244
.endif


add_pitch:
  sty yt
  lda do_port, x
  tay
:
  clc
  lda slide_buffer_lo, x
  adc slide_amt, x
  sta slide_buffer_lo, x
  lda slide_buffer_hi, x
  adc #0
  sta slide_buffer_hi, x
  dey
  bpl :-
  ldy yt
  rts

sub_pitch:
  sty yt
  lda do_port, x
  tay
:
  sec
  lda slide_buffer_lo, x
  sbc slide_amt, x
  sta slide_buffer_lo, x
  lda slide_buffer_hi, x
  sbc #0
  sta slide_buffer_hi, x
  dey
  bpl :-
  ldy yt
  rts


.proc multiply_16bit_unsigned                                             
                ; <T1 * <T2 = AAaa                                        
                ; <T1 * >T2 = BBbb                                        
                ; >T1 * <T2 = CCcc                                        
                ; >T1 * >T2 = DDdd                                        
                ;                                                         
                ;       AAaa                                              
                ;     BBbb                                                
                ;     CCcc                                                
                ; + DDdd                                                  
                ; ----------                                              
                ;   PRODUCT!                                                               

                ; Perform <T1 * <T2 = AAaa
                lda T2+0     
                ldy T1+0         
                mul ya    
                sta PRODUCT+0                   
                sty _AA+1                 

                ; Perform >T1_hi * <T2 = CCcc
                lda T2+0     
                ldy T1+1       
                mul ya     
                sta _cc+1                
                sty _CC+1                           

                lda T2+1   
                ldy T1+0         
                mul ya    
                sta _bb+1                  
                sty _BB+1                             


                lda T2+1   
                ldy T1+1       
                mul ya    
                sta _dd+1                   
                sty PRODUCT+3 

                ; Add the separate multiplications together
                clc                                        
_AA:            lda #0                                     
_bb:            adc #0                                     
                sta PRODUCT+1                              
_BB:            lda #0                                     
_CC:            adc #0                                     
                sta PRODUCT+2                              
                bcc :+                                     
                    inc PRODUCT+3                          
                    clc                                    
                :                                          
_cc:            lda #0                                     
                adc PRODUCT+1                              
                sta PRODUCT+1                              
_dd:            lda #0                                     
                adc PRODUCT+2                              
                sta PRODUCT+2                              
                bcc :+                                     
                    inc PRODUCT+3                          
                :                                          

                ; Saturate the scaled pitch at the DSP limit so callers
                ; never need a separate 16-bit clamp.
                lda PRODUCT+3
                bne :+
                lda PRODUCT+2
                cmp #$40
                bcc :++
:
                lda #$ff
                sta PRODUCT+1
                lda #$3f
                sta PRODUCT+2
:
                rts
.endproc           

insWAVRL:
    .repeat 16, I
        .lobytes (I+1)*525
    .endrepeat

insWAVRH:
    .repeat 16, I
        .hibytes (I+1)*525
    .endrepeat

.include "song.s"
