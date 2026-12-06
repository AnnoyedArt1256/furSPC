from chipchune.furnace.module import FurnaceModule
from chipchune.furnace.data_types import InsFeatureMacro, InsFeatureSNES, InsFeatureAmiga, InsFeatureWaveSynth
from chipchune.furnace.enums import MacroCode, MacroItem, MacroType
from chipchune.furnace.enums import InstrumentType, SNESSusMode, SampleType
import sys, math, os

FORCE_NO_ECHO = os.environ.get("FURSPC_NO_ECHO") == "1"
FORCE_NO_WAVESYNTH = os.environ.get("FURSPC_NO_WAVESYNTH") == "1"

if __name__ == "__main__" and os.environ.get("FURSPC_LOWLEVEL") != "1":
    from convert_cli import main
    raise SystemExit(main())

subsong = 0
note_transpose = 0
dups = {}

# Internal note numbering is biased so that index 0 is the lowest note the
# song needs and index NOTE_BASE is C_0. Songs without negative notes use a
# base of zero (the original 96-entry table); negative notes extend the
# table downward enough to cover them. Set after scanning the patterns.
NOTE_BASE = 0

print(sys.argv)
module = FurnaceModule(sys.argv[1])
if not module.instruments:
    print(
        "error: no instruments found; add at least one instrument in Furnace",
        file=sys.stderr,
    )
    raise SystemExit(1)
non_brr_samples = []
for sample_index, sample in enumerate(module.samples):
    depth = getattr(sample.meta, "depth", None)
    try:
        is_brr = int(depth) == int(SampleType.SNES_BRR.value)
    except (TypeError, ValueError):
        is_brr = False
    if not is_brr:
        non_brr_samples.append((
            sample_index,
            getattr(sample.meta, "name", "") or "unnamed",
            depth,
        ))
if non_brr_samples:
    print(
        "warning: non-BRR sample detected, please fix in furnace",
        file=sys.stderr,
    )
    for sample_index, sample_name, depth in non_brr_samples:
        print(
            f"  sample {sample_index}: {sample_name} (type {depth})",
            file=sys.stderr,
        )
chnum = module.get_num_channels()
flags = module.chips.list[0].flags


def all_effects(mod):
    for pat in mod.patterns:
        if pat.subsong != subsong:
            continue
        for row in pat.data:
            for cmd, val in row.effects:
                yield cmd, val


def instrument_macros(mod, kind):
    for ins in mod.instruments:
        for feature in ins.features:
            if isinstance(feature, InsFeatureMacro):
                for macro in feature.macros:
                    if macro.kind == kind:
                        yield macro


# Furnace stores the linear-pitch mode as a global compat flag.
linear_pitch = 1 if module.compat_flags.linear_pitch != 0 else 0
pitch_slide_speed = int(module.compat_flags.pitch_slide_speed_in_linear)
if pitch_slide_speed < 1:
    pitch_slide_speed = 1
elif pitch_slide_speed > 255:
    pitch_slide_speed = 255

# Panning is only needed when an effect or a panning macro changes it.
# panl/panr otherwise stay at the centered 0x7f default.
pan_used = any(cmd in (0x08, 0x80, 0x81, 0x82) for cmd, _ in all_effects(module))
if not pan_used:
    for kind in (MacroCode.PAN_L, MacroCode.PAN_R):
        for macro in instrument_macros(module, kind):
            if any(isinstance(value, int) and value != 0x7f for value in macro.data):
                pan_used = True
                break
        if pan_used:
            break

# Macro routines and their instrument tables are only needed when the
# corresponding macro exists somewhere in the module.
macro_vol_used = any(True for _ in instrument_macros(module, MacroCode.VOL))
macro_arp_used = any(True for _ in instrument_macros(module, MacroCode.ARP))
macro_wave_used = any(True for _ in instrument_macros(module, MacroCode.WAVE))
macro_spec_used = any(True for _ in instrument_macros(module, MacroCode.EX1))
macro_gain_used = any(True for _ in instrument_macros(module, MacroCode.EX2))
macro_noise_used = any(True for _ in instrument_macros(module, MacroCode.DUTY))
# Quick legato (E6xy/E8xy/E9xy) and the 03xx note-trigger gate each add
# per-channel state and a per-tick routine, so only assemble them when used.
legato_used = any(cmd in (0xE6, 0xE8, 0xE9) for cmd, _ in all_effects(module))
porta_note_used = any(
    cmd == 0x03 and val not in (0, 0xFFFF) for cmd, val in all_effects(module)
)
# Wavetable instruments need their selected wave set on note-on even when
# they have no WAVE macro. Furnace keeps wavetable animation on the first
# frame, so only wave_indices[0] is the default.
wave_default_used = any(
    isinstance(feature, InsFeatureAmiga)
    and feature.use_wave
    and len(module.wavetables) > 0
    for ins in module.instruments
    for feature in ins.features
)
# Furnace macro speed (step length) is per macro; only emit the extra
# counters and tables when at least one macro holds a step for >1 tick.
macro_speed_used = any(
    getattr(macro, "speed", 1) != 1
    for ins in module.instruments
    for feature in ins.features
    if isinstance(feature, InsFeatureMacro)
    for macro in feature.macros
)

# The pitch clamp is only needed when a reachable note can push the final
# DSP pitch past $3FFF. Use the highest pattern note plus the largest
# positive arpeggio macro offset, evaluated at every sample rate.
_song_note_names = ["C_", "Cs", "D_", "Ds", "E_", "F_", "Fs", "G_", "Gs", "A_", "As", "B_"]
_max_note = -1
_min_note = 999
for _pat in module.patterns:
    if _pat.subsong != subsong:
        continue
    for _row in _pat.data:
        try:
            _value = (
                _song_note_names.index(str(_row.note))
                + _row.octave * 12
                + note_transpose
            )
        except (TypeError, ValueError):
            continue
        _max_note = max(_max_note, _value)
        _min_note = min(_min_note, _value)
# Negative notes need a lowered table. Allow one extra octave of downward
# slides below the lowest written note, capped at Furnace's C_-5 floor.
if _min_note < 0:
    NOTE_BASE = min(60, -_min_note + 15)
# Note slides and quick legato can walk below C_0 even when no pattern note
# is written there, so keep the full octave range available for those.
if any(
    cmd in (0xE2, 0xE9) or (cmd == 0xE6 and (val & 0x80))
    for cmd, val in all_effects(module)
):
    NOTE_BASE = max(NOTE_BASE, 60)
_max_arp = 0
for _macro in instrument_macros(module, MacroCode.ARP):
    for _value in _macro.data:
        if isinstance(_value, int) and _value >= 0:
            _max_arp = max(_max_arp, _value)
# Pitch slides, arpeggio and quick legato can push the sounding note above
# the highest note written in the pattern (up to B_7, the clamp limit), so
# include them when deciding whether the $3FFF pitch clamp is needed.
if any(cmd in (0x00, 0x01, 0x04, 0xE1, 0xE6, 0xE8) for cmd, _ in all_effects(module)):
    _max_note = max(_max_note, 95)
if _max_note >= 0:
    _max_note = min(_max_note + _max_arp, 95)
pitch_clamp_used = False
if _max_note >= 0:
    _cnote = 440 * (2 ** (float(12 * 4 - 69 - 0.5) / 12.0))
    for _sample in module.samples:
        _rate = _sample.meta.sample_rate
        if not _rate:
            continue
        _factor = int((_rate / _cnote) * 16)
        _freq = module.meta.tuning * (2 ** ((_max_note - 57) / 12.0))
        _pitch = (((int(_freq) & 0xFFFF) * _factor) >> 8) & 0xFFFF
        if not linear_pitch:
            _pitch += 0x100
        if _pitch > 0x3FFF:
            pitch_clamp_used = True
            break
# The linear path saturates inside the note-table multiply, so no final
# post-finepitch clamp is needed there.
if linear_pitch:
    pitch_clamp_used = False

# Echo is only useful if it is enabled and at least one channel is routed
# to it, either by the initial mask, a 12xx effect, or an EX1 special macro.
echo_on = bool(flags.get('echo', False))
try:
    echo_mask = int(flags.get('echoMask', 0) or 0)
except (TypeError, ValueError):
    echo_mask = 0
echo_toggle_used = any(cmd == 0x12 for cmd, _ in all_effects(module))
echo_used = echo_on and (echo_mask != 0 or echo_toggle_used)
if echo_on and not echo_used:
    for macro in instrument_macros(module, MacroCode.EX1):
        if any(isinstance(value, int) and (value & 2) for value in macro.data):
            echo_used = True
            break
# The 12xx toggle handler is only needed when the song actually uses it.
echo_toggle_used = echo_toggle_used and echo_used
if FORCE_NO_ECHO:
    echo_used = False
    echo_toggle_used = False

# SNES envelope release paths are only needed when an instrument uses them.
snes_env_modes = set()
for ins in module.instruments:
    sn = next((feature for feature in ins.features if type(feature) == InsFeatureSNES), None)
    if sn is None:
        snes_env_modes.add("DIRECT")
    elif not sn.use_env:
        snes_env_modes.add("GAIN")
    elif sn.sus == SNESSusMode.SUS_WITH_REL:
        snes_env_modes.add("REL")
    elif sn.sus == SNESSusMode.SUS_WITH_DEC:
        snes_env_modes.add("DEC")
    elif sn.sus == SNESSusMode.SUS_WITH_EXP:
        snes_env_modes.add("EXP")
    else:
        snes_env_modes.add("DIRECT")

_used_effects = {cmd for cmd, _ in all_effects(module)}
adsr_attack_used = 0x20 in _used_effects
adsr_decay_used = 0x21 in _used_effects
adsr_sustain_used = 0x22 in _used_effects
adsr_release_used = 0x23 in _used_effects
volslide_used = any(cmd in (0x0A, 0xFA, 0xF3, 0xF4) for cmd in _used_effects)
wave_effect_used = 0x10 in _used_effects
noise_toggle_used = 0x11 in _used_effects
noise_freq_effect_used = 0x1D in _used_effects
pitchmod_used = 0x13 in _used_effects
arp_effect_used = 0x00 in _used_effects
legato_mode_used = 0xEA in _used_effects
note_delay_used = 0xED in _used_effects
_effect_values = {}
for _cmd, _val in all_effects(module):
    _effect_values.setdefault(_cmd, set()).add(0 if _val == 0xFFFF else _val)
wave_wave_effect_values = sorted(
    v for v in _effect_values.get(0x10, set())
    if 0 <= v < len(module.wavetables)
) if len(module.wavetables) > 0 else []

pitch_stop_used = any(
    (cmd in (0x01, 0x02, 0x03) and 0 in vals)
    or (cmd in (0xE1, 0xE2) and any((v >> 4) == 0 for v in vals))
    for cmd, vals in _effect_values.items()
)
vibrato_stop_used = any(
    cmd == 0x04
    and any(v == 0 or (v >> 4) == 0 or (v & 15) == 0 for v in vals)
    for cmd, vals in _effect_values.items()
)

# Furnace's virtual tempo is a fraction applied to the fixed tick rate. The
# driver counts it in byte-sized units, so reduce the song's ratio first.
def normalize_virtual_tempo(value):
    try:
        num, den = int(value[0]), int(value[1])
    except (TypeError, ValueError, IndexError):
        return 150, 150
    num = max(1, num)
    den = max(1, den)
    divisor = math.gcd(num, den)
    num //= divisor
    den //= divisor
    # FDxx/FExx only carry one byte, so keep both fields in range.
    while num > 255 or den > 255:
        num = max(1, (num + 1) // 2)
        den = max(1, (den + 1) // 2)
    return num, den

virtual_tempo_n, virtual_tempo_d = normalize_virtual_tempo(
    module.subsongs[subsong].timing.virtual_tempo
)
vtempo_effect_used = any(
    cmd in (0xFD, 0xFE) and val not in (0, 0xFFFF)
    for cmd, val in all_effects(module)
)
virtual_tempo_used = vtempo_effect_used or virtual_tempo_n != virtual_tempo_d


# SNES wavetable synthesizer state. Furnace's DivWaveSynth runs the selected
# effect on a 0..15 waveform, one or more positions per update. This model is
# shared by the assembly generator and the feature gate so only instruments
# that actually produce more than one frame get the runtime updater.
WS_HEIGHT = 15

def wave_effect_value(ws):
    return int(getattr(ws.effect, "value", ws.effect))

def scaled_wave(index, width):
    if index < 0 or index >= len(module.wavetables):
        return [0] * width
    wt = module.wavetables[index]
    if not wt.data or wt.meta.width < 1:
        return [0] * width
    maxv = wt.meta.height - 1
    if maxv < 1:
        return [0] * width
    return [
        max(0, min(WS_HEIGHT,
            (wt.data[min(int(i * wt.meta.width / width), wt.meta.width - 1)]
             * WS_HEIGHT) // maxv))
        for i in range(width)
    ]

def ws_update(out, wave1, wave2, pos, stage, direction, effect, speed,
              params, width):
    p1, p2 = params[0], params[1]
    for _ in range(speed + 1):
        if effect == 0:
            pass
        elif effect == 1:                  # invert
            out[pos] = WS_HEIGHT - out[pos]
        elif effect == 2:                  # add
            out[pos] += min(WS_HEIGHT, p1)
            if out[pos] >= WS_HEIGHT:
                out[pos] -= WS_HEIGHT
        elif effect == 3:                  # subtract
            out[pos] -= min(WS_HEIGHT, p1)
            if out[pos] < 0:
                out[pos] += WS_HEIGHT
        elif effect == 4:                  # average
            nxt = 0 if pos + 1 >= width else pos + 1
            out[pos] = (128 + out[pos] * (256 - p1) + out[nxt] * p1) >> 8
            out[pos] = max(0, min(WS_HEIGHT, out[pos]))
        elif effect == 5:                  # phase
            out[pos] = wave1[(pos + stage) % width]
        elif effect == 6:                  # chorus
            out[pos] = (wave1[pos] + wave1[(pos + stage) % width]) >> 1
        elif effect == 129:                # wipe
            out[pos] = wave2[pos] if (stage & 1) else wave1[pos]
            out[pos] = max(0, min(WS_HEIGHT, out[pos]))
        elif effect == 130:                # fade
            out[pos] = wave1[pos] + (((wave2[pos] - wave1[pos]) * stage) >> 9)
        elif effect == 131:                # ping-pong
            out[pos] = wave1[pos] + (((wave2[pos] - wave1[pos]) * stage) >> 8)
        elif effect == 132:                # overlay
            out[pos] += wave2[pos]
            if out[pos] >= WS_HEIGHT:
                out[pos] -= WS_HEIGHT
        elif effect == 133:                # negative overlay
            out[pos] -= wave2[pos]
            if out[pos] < 0:
                out[pos] += WS_HEIGHT
        elif effect == 134:                # slide
            newpos = (pos + stage) % (width * 2)
            out[pos] = wave2[newpos - width] if newpos >= width else wave1[newpos]
        elif effect == 135:                # mix
            out[pos] = (wave1[pos] + wave2[(pos + stage) % width]) >> 1
        elif effect == 136:                # phase mod
            factor = p2 - stage
            if factor < 0:
                factor = 0
            mod = (wave2[pos] * factor * width) // (64 * (WS_HEIGHT + 1))
            out[pos] = wave1[(pos + mod) % width]
        pos += 1
        if pos >= width:
            pos = 0
            if effect == 5:
                stage = (stage + 1) % width
            elif effect == 6:
                stage = (stage + p1) % width
            elif effect == 129:
                stage ^= 1
            elif effect == 130:
                stage = min(512, stage + 1 + p1)
            elif effect == 131:
                if direction:
                    stage -= 1 + p1
                    if stage <= 0:
                        direction = False
                        stage = 0
                else:
                    stage += 1 + p1
                    if stage >= 256:
                        direction = True
                        stage = 256
            elif effect == 134:
                stage = (stage + 1) % (width * 2)
            elif effect == 135:
                stage = (stage + p1) % width
            elif effect == 136:
                stage = min(p2, stage + p1)
    return out, pos, stage, direction

def wave_synth_is_dynamic(ins):
    if FORCE_NO_WAVESYNTH:
        return False
    am = next((f for f in ins.features if isinstance(f, InsFeatureAmiga)), None)
    ws = next((f for f in ins.features if isinstance(f, InsFeatureWaveSynth)), None)
    if not am or not am.use_wave or not ws or not ws.enabled:
        return False
    if len(module.wavetables) < 1:
        return False
    effect = wave_effect_value(ws)
    if effect == 0:
        return False
    p1, p2 = ws.params[0], ws.params[1]
    if effect in (2, 3, 4) and p1 == 0:
        return False
    width = max(16, min(256, ((am.wave_len + 1) >> 4) << 4))
    w1 = scaled_wave(max(0, min(len(module.wavetables) - 1, ws.wave_indices[0])), width)
    w2 = scaled_wave(max(0, min(len(module.wavetables) - 1, ws.wave_indices[1])), width)
    out = w1.copy()
    pos = 0
    stage = 0
    direction = False
    initial = out.copy()
    # Ignore rate_divider: it only slows the same frame sequence.
    for _ in range(max(64, width * 4 + 8)):
        out, pos, stage, direction = ws_update(
            out, w1, w2, pos, stage, direction, effect, ws.speed,
            ws.params, width
        )
        if out != initial:
            return True
    return False

wave_synth_used = any(wave_synth_is_dynamic(ins) for ins in module.instruments)
ws_effects_used = set()
for ins in module.instruments:
    if not wave_synth_is_dynamic(ins):
        continue
    ws = next((f for f in ins.features if isinstance(f, InsFeatureWaveSynth)), None)
    if ws is not None:
        ws_effects_used.add(wave_effect_value(ws))
WS_WAVE2_EFFECTS = {129, 130, 131, 132, 133, 134, 135, 136}
WS_STAGE_EFFECTS = {5, 6, 129, 130, 131, 134, 135, 136}
WS_MOD_WIDTH_EFFECTS = {5, 6, 135, 136}
ws_use_wave2 = bool(ws_effects_used & WS_WAVE2_EFFECTS)
ws_use_stage = bool(ws_effects_used & WS_STAGE_EFFECTS)
ws_use_mod_width = bool(ws_effects_used & WS_MOD_WIDTH_EFFECTS)
ws_use_mod2 = 134 in ws_effects_used
ws_use_dir = 131 in ws_effects_used
ws_max_width = 0
ws_ins_width = {}
for ins_index, ins in enumerate(module.instruments):
    am = next((f for f in ins.features if isinstance(f, InsFeatureAmiga)), None)
    if am and am.use_wave and wave_synth_is_dynamic(ins):
        wl = max(16, min(256, ((am.wave_len + 1) >> 4) << 4))
        ws_max_width = max(ws_max_width, wl)
        ws_ins_width[ins_index] = wl
if ws_max_width == 0:
    ws_max_width = 16

# Allocate per-channel output/BRR buffers from the largest dynamic
# instrument that can actually reach that channel. The driver accesses both
# through pointer tables, so channels do not need a shared stride.
ws_channel_widths = [16] * chnum
ws_channel_insts = [set() for _ in range(chnum)]
_ch_cur_ins = [0] * chnum
for _pat in module.patterns:
    if _pat.subsong != subsong or _pat.channel >= chnum:
        continue
    _ch = _pat.channel
    for _row in _pat.data:
        _ins_changed = False
        if _row.instrument != 0xFFFF:
            _ch_cur_ins[_ch] = _row.instrument
            _ins_changed = True
        for _cmd, _val in _row.effects:
            if _cmd == 0xFB and _val not in (0xFFFF,):
                _ch_cur_ins[_ch] = _val
                _ins_changed = True
        if _ins_changed or str(_row.note) != "__":
            ws_channel_insts[_ch].add(_ch_cur_ins[_ch])
for _ch in range(chnum):
    _has_dynamic = False
    for _ins_index in ws_channel_insts[_ch]:
        if _ins_index in ws_ins_width:
            _has_dynamic = True
            ws_channel_widths[_ch] = max(
                ws_channel_widths[_ch], ws_ins_width[_ins_index]
            )
    if not _has_dynamic:
        ws_channel_widths[_ch] = 0
ws_brr_offsets = []
ws_out_offsets = []
_brr_pos = 0
_out_pos = 0
for _w in ws_channel_widths:
    ws_brr_offsets.append(_brr_pos)
    ws_out_offsets.append(_out_pos)
    _brr_pos += 9 * (_w // 16)
    _out_pos += _w
ws_buf_total = _brr_pos if wave_synth_used else 0
ws_out_total = _out_pos if wave_synth_used else 0

# A speed pattern is a groove: Furnace cycles through all of its values, so
# the driver carries the whole pattern rather than assuming two speeds.
raw_speeds = module.subsongs[subsong].speed_pattern
if raw_speeds:
    speed_pattern = [
        max(1, min(255, int(speed))) for speed in raw_speeds[:16]
    ]
else:
    try:
        fallback = int(module.subsongs[subsong].timing.speed[0])
    except (TypeError, ValueError, IndexError):
        fallback = 6
    speed_pattern = [max(1, min(255, fallback or 6))]
speed_type = len(speed_pattern)

with open("src/features.inc", "w") as feature_file:
    feature_file.write("; generated by convert_to_asm.py\n")
    feature_file.write(".define LINEAR_PITCH %d\n" % linear_pitch)
    feature_file.write(".define PITCH_SLIDE_SPEED %d\n" % pitch_slide_speed)
    feature_file.write(".define PAN_ENABLE %d\n" % (1 if pan_used else 0))
    feature_file.write(".define ECHO_ENABLE %d\n" % (1 if echo_used else 0))
    feature_file.write(".define ECHO_TOGGLE %d\n" % (1 if echo_toggle_used else 0))
    feature_file.write(".define EFFECT_COUNT %d\n" % (24 + int(bool(echo_toggle_used))))
    feature_file.write(".define SNES_ENV_DIRECT %d\n" % (1 if "DIRECT" in snes_env_modes else 0))
    feature_file.write(".define SNES_ENV_REL %d\n" % (1 if "REL" in snes_env_modes else 0))
    feature_file.write(".define SNES_ENV_DEC %d\n" % (1 if "DEC" in snes_env_modes else 0))
    feature_file.write(".define SNES_ENV_EXP %d\n" % (1 if "EXP" in snes_env_modes else 0))
    feature_file.write(".define SNES_ENV_GAIN %d\n" % (1 if "GAIN" in snes_env_modes else 0))
    feature_file.write(".define MACRO_VOL %d\n" % (1 if macro_vol_used else 0))
    feature_file.write(".define MACRO_ARP %d\n" % (1 if macro_arp_used else 0))
    feature_file.write(".define MACRO_WAVE %d\n" % (1 if macro_wave_used else 0))
    feature_file.write(".define MACRO_SPEC %d\n" % (1 if macro_spec_used else 0))
    feature_file.write(".define MACRO_GAIN %d\n" % (1 if macro_gain_used else 0))
    feature_file.write(".define MACRO_NOISE %d\n" % (1 if macro_noise_used else 0))
    feature_file.write(".define MACRO_SPEED %d\n" % (1 if macro_speed_used else 0))
    feature_file.write(".define PITCH_CLAMP %d\n" % (1 if pitch_clamp_used else 0))
    feature_file.write(".define WAVE_DEFAULT %d\n" % (1 if wave_default_used else 0))
    feature_file.write(".define WAVE_SYNTH %d\n" % (1 if wave_synth_used else 0))
    feature_file.write(".define WS_MAX_WIDTH %d\n" % ws_max_width)
    for _eff, _name in (
        (1, "INVERT"), (2, "ADD"), (3, "SUBTRACT"), (4, "AVERAGE"),
        (5, "PHASE"), (6, "CHORUS"), (129, "WIPE"), (130, "FADE"),
        (131, "PING"), (132, "OVERLAY"), (133, "NEG_OVERLAY"),
        (134, "SLIDE"), (135, "MIX"), (136, "PHASEMOD"),
    ):
        feature_file.write(".define WS_EFFECT_%s %d\n" % (_name, 1 if _eff in ws_effects_used else 0))
    feature_file.write(".define WS_USE_WAVE2 %d\n" % (1 if ws_use_wave2 else 0))
    feature_file.write(".define WS_USE_STAGE %d\n" % (1 if ws_use_stage else 0))
    feature_file.write(".define WS_USE_MOD_WIDTH %d\n" % (1 if ws_use_mod_width else 0))
    feature_file.write(".define WS_USE_MOD2 %d\n" % (1 if ws_use_mod2 else 0))
    feature_file.write(".define WS_USE_DIR %d\n" % (1 if ws_use_dir else 0))
    feature_file.write(".define WS_BUF_TOTAL %d\n" % ws_buf_total)
    feature_file.write(".define WS_OUT_TOTAL %d\n" % ws_out_total)
    feature_file.write(".define LEGATO_EFFECT %d\n" % (1 if legato_used else 0))
    feature_file.write(".define PORTA_NOTE %d\n" % (1 if porta_note_used else 0))
    feature_file.write(".define NOTE_BASE %d\n" % NOTE_BASE)
    feature_file.write(".define EFFECT_ADSR_A %d\n" % (1 if adsr_attack_used else 0))
    feature_file.write(".define EFFECT_ADSR_D %d\n" % (1 if adsr_decay_used else 0))
    feature_file.write(".define EFFECT_ADSR_S %d\n" % (1 if adsr_sustain_used else 0))
    feature_file.write(".define EFFECT_ADSR_R %d\n" % (1 if adsr_release_used else 0))
    feature_file.write(".define EFFECT_VOLSLIDE %d\n" % (1 if volslide_used else 0))
    feature_file.write(".define EFFECT_WAVE %d\n" % (1 if wave_effect_used else 0))
    feature_file.write(".define EFFECT_NOISE_TOGGLE %d\n" % (1 if noise_toggle_used else 0))
    feature_file.write(".define EFFECT_NOISE_FREQ %d\n" % (1 if noise_freq_effect_used else 0))
    feature_file.write(".define EFFECT_PITCHMOD %d\n" % (1 if pitchmod_used else 0))
    feature_file.write(".define EFFECT_ARP %d\n" % (1 if arp_effect_used else 0))
    feature_file.write(".define EFFECT_LEGATO %d\n" % (1 if legato_mode_used else 0))
    feature_file.write(".define EFFECT_NOTE_DELAY %d\n" % (1 if note_delay_used else 0))
    feature_file.write(".define EFFECT_PITCH_STOP %d\n" % (1 if pitch_stop_used else 0))
    feature_file.write(".define EFFECT_VIBRATO_STOP %d\n" % (1 if vibrato_stop_used else 0))
    feature_file.write(".define VIRTUAL_TEMPO %d\n" % (1 if virtual_tempo_used else 0))
    feature_file.write(".define EFFECT_VTEMPO %d\n" % (1 if vtempo_effect_used else 0))
    feature_file.write(".define VIRTUAL_TEMPO_N %d\n" % virtual_tempo_n)
    feature_file.write(".define VIRTUAL_TEMPO_D %d\n" % virtual_tempo_d)
    feature_file.write(".define SPEED_COUNT %d\n" % speed_type)
    feature_file.write(".define LOOP_ENABLE 1\n")

song_clock = module.subsongs[subsong].timing.clock_speed
print(module.subsongs[subsong].timing.clock_speed)
notes = ["C_","Cs","D_","Ds","E_","F_","Fs","G_","Gs","A_","As","B_"]

def comp(pat):
    i = 0
    o = []
    starts = []
    origins = []
    n = 0
    while i < len(pat):
        j = i
        k = 0
        if pat[i] == 0x7F:
            # extended low note: prefix plus biased note index
            i += 2
            n = 2
        elif pat[i] >= 0x40 and pat[i] < 128: i += 1
        elif pat[i] == 0xFB: i += 2
        elif pat[i] == 0xFC: i += 2
        elif pat[i] == 0xE0: i += 2
        elif pat[i] == 0xE1: i += 2
        elif pat[i] == 0xE2: i += 2
        elif pat[i] == 0xE3: i += 2
        elif pat[i] == 0xE4: i += 2
        elif pat[i] == 0xE5: i += 3
        elif pat[i] == 0xE6: i += 2
        elif pat[i] == 0xE7: i += 3
        elif pat[i] == 0xE8: i += 2
        elif pat[i] == 0xE9: i += 3
        elif pat[i] == 0xEA: i += 3
        elif pat[i] == 0xEB: i += 2
        elif pat[i] == 0xEC: i += 2
        elif pat[i] == 0xED: i += 2
        elif pat[i] == 0xEE: i += 4
        elif pat[i] == 0xEF: i += 1
        elif pat[i] == 0xF0: i += 1
        elif pat[i] == 0xF1: i += 1
        elif pat[i] == 0xF2: i += 1
        elif pat[i] == 0xF3: i += 3
        elif pat[i] == 0xF4: i += 2
        elif pat[i] == 0xF5: i += 2
        elif pat[i] == 0xF6: i += 2
        elif pat[i] == 0xF7: i += 3
        elif pat[i] == 0xF8: i += 2
        elif pat[i] == 0xF9: i += 3
        elif pat[i] == 0xFA: i += 3
        elif pat[i] == 0xFF: i += 2
        elif pat[i] == 0xFD:
            i += 1
            n = 2
        elif pat[i] == 0xFE:
            i += 1
            n = 2
        elif pat[i] >= 128:
            i += 1
            n = 2
        else:
            k = 1
            if n == 0:
                o.append(pat[i])
                origins.append(i)
            elif pat[i] > 1:
                o.append(pat[i]-1)
                origins.append(i)
            #print(i,pat[i])
            i += 1
            starts.append(len(o))
        n = max(n-1,0)
        if k == 0:
            o.extend(pat[j:i])
            origins.extend(range(j, i))
    #print(pat,"\n",o,"\n")
    return o, starts, origins

def compress_loops(data, starts):
    """
    Replace adjacent repeated row passages with the driver's loop command:
        0x7F, 0x80|count, length_lo, length_hi, <block bytes>
    The command replays <block> count times. Blocks are only taken between
    row starts so the driver's per-row loop check always sees a valid
    boundary.
    """
    n = len(data)
    bounds = sorted(set(s for s in starts if 0 <= s <= n))
    if not bounds or bounds[-1] != n:
        bounds.append(n)
    bset = set(bounds)
    bindex = {b: k for k, b in enumerate(bounds)}
    out = []
    i = 0
    used = False
    while i < n:
        best = None
        if i in bset:
            for j in bounds[bindex[i] + 1:]:
                length = j - i
                if length < 1:
                    continue
                if i + length > n:
                    break
                count = 1
                k = j
                while (k + length <= n and k in bset and
                       (k + length) in bset and
                       data[i:j] == data[k:k + length]):
                    count += 1
                    k += length
                    if count >= 127:
                        break
                if count >= 2:
                    saving = (count - 1) * length - 4
                    if saving > 0 and (best is None or saving > best[0]):
                        best = (saving, length, count)
        if best is not None:
            _, length, count = best
            out.extend([0x7F, 0x80 | count,
                        length & 0xFF, (length >> 8) & 0xFF])
            out.extend(data[i:i + length])
            i += length * count
            used = True
        else:
            out.append(data[i])
            i += 1
    return out, used

def patch_ed_skips(data, starts, origins, ed_rows):
    """Fill the ED skip arguments with the distance to the next row."""
    output_index = {source: index for index, source in enumerate(origins)}
    boundaries = sorted(set([0, len(data)] + [start for start in starts if 0 <= start <= len(data)]))
    for source, duration_source in ed_rows:
        index = output_index.get(source)
        if index is None:
            continue
        end = len(data)
        for boundary in boundaries:
            if boundary >= index + 4:
                end = boundary
                break
        # If the compressed stream kept this row's duration byte, point at
        # it so the normal advance consumes it. Otherwise the next row starts
        # immediately, matching comp's omission of a default duration of 1.
        skip = end - (index + 4)
        if duration_source in output_index:
            skip -= 1
        skip = max(0, min(0xFFFF, skip))
        data[index + 2] = skip & 0xFF
        data[index + 3] = (skip >> 8) & 0xFF

def conv_pattern(pattern, start_ins=-1):
    out = [0]
    ed_rows = []
    oldtemp = [0,0]
    r = 0
    bitind = 0
    oldins = start_ins
    for row in pattern.data:
        temp = []
        ed_temp_indices = []
        notnote = 0
        new_byte = 0
        if row.instrument != 65535 and oldins != row.instrument:
            new_byte = 1
            if row.instrument < 0x3f:
                temp.append(row.instrument+0x40)
            else:
                temp.append(0xFB)
                temp.append(row.instrument)
            oldins = row.instrument
        if row.volume != 65535:
            new_byte = 1
            temp.append(0xFC)
            temp.append(row.volume&127)

        hasEffect = [-1,-1]
        has0Dxx = -1
        for l in row.effects:
            k = list(l)
            if k[1] == 65535:
                k[1] = 0

            if k[0] == 0xFD or k[0] == 0xFE:
                # Furnace virtual tempo numerator/denominator. F9 is the
                # driver's parameter command; ADSR uses sub-ops 0-3.
                if k[1] > 0:
                    new_byte = 1
                    temp.extend([0xF9, 4 if k[0] == 0xFD else 5, k[1] & 0xFF])
                continue
            if k[0] == 0xD:
                new_byte = 1
                has0Dxx = k[1]
                continue
            if k[0] == 0x0B:
                new_byte = 1
                temp.extend([0xED, k[1]])
                has0Dxx = 0
                continue
            if k[0] == 0x09 or k[0] == 0x0F:
                grooves = module.subsongs[subsong].grooves
                new_byte = 1
                if grooves:
                    if k[0] == 0x09:
                        # 09xx selects a groove pattern.
                        if 0 <= k[1] < len(grooves):
                            vals = grooves[k[1]]
                            if vals:
                                temp.extend([0xE0, vals[0] & 0xFF])
                                if len(vals) > 1:
                                    temp.extend([0xE1, vals[1] & 0xFF])
                    elif k[1] > 0:
                        # With grooves present, 0Fxx changes the first speed.
                        temp.extend([0xE0, k[1]])
                elif k[1] > 0:
                    if speed_type == 2 and k[0] == 0x0F:
                        temp.extend([0xE1, k[1]])
                    else:
                        temp.extend([0xE0, k[1]])
                continue
            if k[0] >= 0x01 and k[0] <= 0x03 and k[1] == 0:
                new_byte = 1
                temp.extend([0xF1])
                continue
            if ((k[0] == 0xE1 or k[0] == 0xE2) and (k[1]>>4) == 0):
                new_byte = 1
                temp.extend([0xF1])
                continue
            if k[0] == 0x00:
                new_byte = 1
                temp.extend([0xE2, k[1]])
                continue
            if k[0] == 0x01:
                new_byte = 1
                temp.extend([0xE3, k[1]])
                continue
            if k[0] == 0x02:
                new_byte = 1
                temp.extend([0xE4, k[1]])
                continue
            if k[0] == 0x03 and k[1] == 0:
                new_byte = 1
                temp.extend([0xF1])
                continue
            if k[0] == 0x03 and k[1] > 0:
                # 03xx needs a target note. A row with only the effect
                # continues the previous slide; there is no new target.
                if str(row.note) in notes:
                    new_byte = 1
                    target = notes.index(str(row.note))+(row.octave*12)+note_transpose
                    target = max(min(target, 95), -NOTE_BASE) + NOTE_BASE
                    temp.extend([0xE5, k[1], target])
                continue
            if k[0] == 0x04:
                new_byte = 1
                # Furnace stores an empty effect value as -1 and plays it as 0.
                vib = 0 if k[1] == 0xFFFF else (k[1] & 0xFF)
                if vib == 0 or (vib >> 4) == 0 or (vib & 15) == 0:
                    temp.extend([0xF2])
                else:
                    temp.extend([0xE6, vib])
                continue
            if k[0] in (0xE6, 0xE8, 0xE9):
                # Delayed legato: transpose the current note by y semitones
                # after x ticks. A zero y cancels a pending transposition.
                new_byte = 1
                amount = k[1] & 0x0f
                if amount == 0:
                    temp.extend([0xFA, 0, 0])
                else:
                    if k[0] == 0xE6:
                        delay = ((k[1] >> 4) & 0x07) + 1
                        signed = -amount if k[1] & 0x80 else amount
                    elif k[0] == 0xE8:
                        delay = ((k[1] >> 4) & 0x0f) + 1
                        signed = amount
                    else:
                        delay = ((k[1] >> 4) & 0x0f) + 1
                        signed = -amount
                    temp.extend([0xFA, delay, signed & 0xff])
                continue
            if k[0] == 0x08:
                new_byte = 1
                left = ((k[1] >> 4) | (k[1] & 0xf0)) >> 1
                right = ((k[1] & 0x0f) | ((k[1] & 0x0f) << 4)) >> 1
                temp.extend([0xE7, left & 0x7f, right & 0x7f])
                continue
            if k[0] == 0x80:
                new_byte = 1
                temp.extend([0xE7, min(255-k[1], 127), min(k[1], 127)])
                continue
            if k[0] == 0x81:
                new_byte = 1
                temp.extend([0xE8, (k[1] >> 1) & 0x7f])
                continue
            if k[0] == 0x82:
                new_byte = 1
                temp.extend([0xE8, 0x80 | ((k[1] >> 1) & 0x7f)])
                continue
            if k[0] in (0x0A, 0xFA, 0xF3, 0xF4):
                new_byte = 1
                value = k[1] & 0xFF
                speed = 0
                if k[0] == 0x0A:
                    if value & 0x0F:
                        speed = -(value & 0x0F) * 64
                    elif value >> 4:
                        speed = (value >> 4) * 64
                elif k[0] == 0xFA:
                    if value & 0x0F:
                        speed = -(value & 0x0F) * 256
                    elif value >> 4:
                        speed = (value >> 4) * 256
                elif k[0] == 0xF3:
                    speed = value
                else:
                    speed = -value
                temp.extend([0xF3, speed & 0xFF, (speed >> 8) & 0xFF])
                continue
            if k[0] == 0xE1:
                new_byte = 1
                temp.extend([0xE9, k[1]>>4, k[1]&15])
                continue
            if k[0] == 0xE2:
                new_byte = 1
                temp.extend([0xEA, k[1]>>4, k[1]&15])
                continue
            if k[0] == 0xE5:
                new_byte = 1
                temp.extend([0xEB, k[1]])
                continue
            if k[0] == 0xEC:
                new_byte = 1
                temp.extend([0xEC, k[1]])
                continue
            if k[0] == 0xED:
                new_byte = 1
                # Two placeholder bytes are filled with the distance to the
                # next row in the final pattern data (see patch_ed_skips).
                ed_temp_indices.append(len(temp))
                temp.extend([0xEE, k[1], 0, 0])
                continue
            if k[0] == 0xEA:
                new_byte = 1
                if k[1] == 0:
                    temp.extend([0xEF])
                else:
                    temp.extend([0xF0])
                continue
            if k[0] == 0x10:
                new_byte = 1
                temp.extend([0xF4,k[1]])
                continue
            if k[0] == 0x11:
                new_byte = 1
                temp.extend([0xF5,k[1]])
                continue
            if k[0] == 0x12 and echo_toggle_used:
                # 12xx: toggle this channel's EON bit
                new_byte = 1
                temp.extend([0xF8,k[1]])
                continue
            if k[0] >= 0x20 and k[0] <= 0x23:
                new_byte = 1
                temp.extend([0xF9, k[0]-0x20, k[1]&0xff])
                continue
            if k[0] == 0x1D:
                new_byte = 1
                temp.extend([0xF6,k[1]])
                continue
            if k[0] == 0x13:
                new_byte = 1
                temp.extend([0xF7,0x00,k[1]])
                continue

        if str(row.note) == "OFF_REL":
            notnote = 1
            new_byte = 1
            temp.append(0xFD)
        elif str(row.note) == "REL":
            notnote = 1
            new_byte = 1
            temp.append(0xFD)
        elif str(row.note) == "OFF":
            notnote = 1
            new_byte = 1
            temp.append(0xFE)
        elif str(row.note) == "__":
            notnote = 1
        else:
            new_byte = 1
            note_value = notes.index(str(row.note))+(row.octave*12)+note_transpose
            if note_value < 0:
                # 0x7F means "extended note": the next byte is the biased
                # internal note index, which covers C_-5 through B_-1.
                temp.extend([0x7F, max(note_value, -NOTE_BASE) + NOTE_BASE])
            else:
                temp.append(min(note_value, 0xDF-0x80)+0x80)

        if new_byte == 1:
            temp.append(0)
        temp_base = len(out)
        out.extend(temp)
        durpass = False
        if out[-1] >= 63:
            out.append(0)
        if has0Dxx > -1:
            out[-1] += 1
            duration_index = len(out) - 1
            for bound in ed_temp_indices:
                ed_rows.append((temp_base + bound, duration_index))
            if out[0] == 0:
                out = out[1:]
                ed_rows = [(ed - 1, dur - 1) for ed, dur in ed_rows]
            out.extend([0xFF, has0Dxx])
            return out, ed_rows, oldins
        out[-1] += 1
        duration_index = len(out) - 1
        for bound in ed_temp_indices:
            ed_rows.append((temp_base + bound, duration_index))
        r += 1
    out.extend([0xFF, 0])
    if out[0] == 0:
        out = out[1:]
        ed_rows = [(ed - 1, dur - 1) for ed, dur in ed_rows]
    return out, ed_rows, oldins

f = open("src/song.s","w")

f.write("song_data_start:\n")
f.write("TIMER_HZ = "+str(round(song_clock))+"\n")

if echo_used:
    f.write("echo_info:\n.byte ")
    try:
        print(flags)
        f.write(str(0 if bool(flags['echo']) else 32)+", ")
        f.write(str(int(flags['echoVolL'])&0xff)+", ")
        f.write(str(int(flags['echoVolR'])&0xff)+", ")
        f.write(str(int(flags['echoFeedback'])&0xff)+", ")
        f.write(str(int(flags['echoDelay'])&15)+", ")
        for i in range(8):
            f.write(str(int(flags["echoFilter"+str(i)])&0xff)+", ")

        f.write(str(0xf8-((int(flags['echoDelay'])&15)<<3))+", ")
        f.write(str(int(flags['echoMask']))+"\n")
    except:
        f.write("32, 0, 0, 0, 0, ")
        for i in range(8):
            f.write("0, ")
        f.write("248, 0\n")

relV = []
relA = []
relD = []
relS = []
relN = []
relPL = []
relPR = []
relG = []
spdV = []
spdA = []
spdD = []
spdS = []
spdG = []
spdPL = []
spdPR = []
spdN = []

f.write("ticks_init:\n.byte ")
f.write(", ".join(str(speed) for speed in speed_pattern) + "\n")

f.write(".if MACRO_VOL\n")
f.write("insVL:\n")
f.write(".lobytes ")
for i in range(len(module.instruments)):
    f.write("ins"+str(i)+"V")
    if i == len(module.instruments)-1:
        f.write("\n")
    else:
        f.write(", ")
f.write("insVH:\n")
f.write(".hibytes ")
for i in range(len(module.instruments)):
    f.write("ins"+str(i)+"V")
    if i == len(module.instruments)-1:
        f.write("\n")
    else:
        f.write(", ")
f.write(".endif\n")

f.write(".if MACRO_ARP\n")
f.write("insAL:\n")
f.write(".lobytes ")
for i in range(len(module.instruments)):
    f.write("ins"+str(i)+"A")
    if i == len(module.instruments)-1:
        f.write("\n")
    else:
        f.write(", ")
f.write("insAH:\n")
f.write(".hibytes ")
for i in range(len(module.instruments)):
    f.write("ins"+str(i)+"A")
    if i == len(module.instruments)-1:
        f.write("\n")
    else:
        f.write(", ")
f.write(".endif\n")

f.write(".if MACRO_WAVE\n")
f.write("insDL:\n")
f.write(".lobytes ")
for i in range(len(module.instruments)):
    f.write("ins"+str(i)+"D")
    if i == len(module.instruments)-1:
        f.write("\n")
    else:
        f.write(", ")
f.write("insDH:\n")
f.write(".hibytes ")
for i in range(len(module.instruments)):
    f.write("ins"+str(i)+"D")
    if i == len(module.instruments)-1:
        f.write("\n")
    else:
        f.write(", ")
f.write(".endif\n")

f.write("insEL:\n")
f.write(".lobytes ")
for i in range(len(module.instruments)):
    f.write("ins"+str(i)+"E")
    if i == len(module.instruments)-1:
        f.write("\n")
    else:
        f.write(", ")
f.write("insEH:\n")
f.write(".hibytes ")
for i in range(len(module.instruments)):
    f.write("ins"+str(i)+"E")
    if i == len(module.instruments)-1:
        f.write("\n")
    else:
        f.write(", ")


f.write(".if MACRO_SPEC\n")
f.write("insSL:\n")
f.write(".lobytes ")
for i in range(len(module.instruments)):
    f.write("ins"+str(i)+"S")
    if i == len(module.instruments)-1:
        f.write("\n")
    else:
        f.write(", ")
f.write("insSH:\n")
f.write(".hibytes ")
for i in range(len(module.instruments)):
    f.write("ins"+str(i)+"S")
    if i == len(module.instruments)-1:
        f.write("\n")
    else:
        f.write(", ")
f.write(".endif\n")


f.write(".if MACRO_GAIN\n")
f.write("insGL:\n")
f.write(".lobytes ")
for i in range(len(module.instruments)):
    f.write("ins"+str(i)+"G")
    if i == len(module.instruments)-1:
        f.write("\n")
    else:
        f.write(", ")
f.write("insGH:\n")
f.write(".hibytes ")
for i in range(len(module.instruments)):
    f.write("ins"+str(i)+"G")
    if i == len(module.instruments)-1:
        f.write("\n")
    else:
        f.write(", ")
f.write(".endif\n")


f.write(".if MACRO_NOISE\n")
f.write("insNL:\n")
f.write(".lobytes ")
for i in range(len(module.instruments)):
    f.write("ins"+str(i)+"N")
    if i == len(module.instruments)-1:
        f.write("\n")
    else:
        f.write(", ")
f.write("insNH:\n")
f.write(".hibytes ")
for i in range(len(module.instruments)):
    f.write("ins"+str(i)+"N")
    if i == len(module.instruments)-1:
        f.write("\n")
    else:
        f.write(", ")
f.write(".endif\n")

if pan_used:
    f.write("insPLL:\n")
    f.write(".lobytes ")
    for i in range(len(module.instruments)):
        f.write("ins"+str(i)+"PL")
        if i == len(module.instruments)-1:
            f.write("\n")
        else:
            f.write(", ")
    f.write("insPLH:\n")
    f.write(".hibytes ")
    for i in range(len(module.instruments)):
        f.write("ins"+str(i)+"PL")
        if i == len(module.instruments)-1:
            f.write("\n")
        else:
            f.write(", ")

    f.write("insPRL:\n")
    f.write(".lobytes ")
    for i in range(len(module.instruments)):
        f.write("ins"+str(i)+"PR")
        if i == len(module.instruments)-1:
            f.write("\n")
        else:
            f.write(", ")
    f.write("insPRH:\n")
    f.write(".hibytes ")
    for i in range(len(module.instruments)):
        f.write("ins"+str(i)+"PR")
        if i == len(module.instruments)-1:
            f.write("\n")
        else:
            f.write(", ")


all_wavs = []

if len(module.wavetables) > 0:
    for i in range(len(module.wavetables)):
        data = module.wavetables[i].data
        wav = []
        for j in range(128):
            l = module.wavetables[i].meta.width/128
            k = min(int(j*l),module.wavetables[i].meta.width-1)
            fuck = int((data[k]/(module.wavetables[i].meta.height-1))*15)&15
            wav.append((fuck-8)&15)
        all_wavs.append(wav)

adsrModes = []
wav_lens = []
default_waves = []
pre_waves = {}
pre_raw = {}
env_dups = {}
has_noise = []
ws_dyn_flags = []
ws_effects = []
ws_rates = []
ws_speeds = []
ws_p1 = []
ws_p2 = []
ws_p3 = []
ws_p4 = []
ws_globals = []
ws_wave2s = []
for i in range(len(module.instruments)):
    features = module.instruments[i].features
    spd_v = spd_a = spd_d = spd_s = spd_g = 1
    spd_pl = spd_pr = spd_n = 1

    a = filter(
        lambda x: (
            type(x) == InsFeatureAmiga
        ), features
    )

    use_wave = False
    default_wave = 0
    ws_dyn = 0
    ws_effect = ws_rate = ws_speed = 0
    ws_pars = [0, 0, 0, 0]
    ws_global = 0
    ws_wave2 = 0
    f.write("ins"+str(i)+"W:\n")
    for j in a:
        if j.use_wave and len(module.wavetables) > 0:
            synth = None
            macros = None
            for feature in features:
                if type(feature) == InsFeatureWaveSynth:
                    synth = feature
                elif type(feature) == InsFeatureMacro:
                    macros = feature

            # Use only the wavetables the instrument actually selects.
            # A static synth is still emitted as a looping BRR wavetable; if
            # the synth animates, the runtime driver owns a BRR buffer and
            # these tables become the source data for that buffer.
            ws_dyn = 1 if wave_synth_is_dynamic(module.instruments[i]) else 0
            used_waves = []
            if synth is not None and synth.enabled:
                w = synth.wave_indices[0]
                if 0 <= w < len(module.wavetables):
                    used_waves.append(w)
                if wave_effect_value(synth) in WS_WAVE2_EFFECTS:
                    w = synth.wave_indices[1]
                    if 0 <= w < len(module.wavetables) and w not in used_waves:
                        used_waves.append(w)
            if ws_dyn:
                for w in wave_wave_effect_values:
                    if w not in used_waves:
                        used_waves.append(w)
            if macros is not None:
                for macro in macros.macros:
                    if macro.kind != MacroCode.WAVE:
                        continue
                    for value in macro.data:
                        if isinstance(value, int) and 0 <= value < len(module.wavetables) and value not in used_waves:
                            used_waves.append(value)
            if not used_waves:
                used_waves.append(0)

            if synth is not None and synth.enabled and 0 <= synth.wave_indices[0] < len(module.wavetables):
                default_wave = synth.wave_indices[0]
            else:
                default_wave = used_waves[0]

            wl = max(16, min(256, ((j.wave_len+1)>>4)<<4))
            wav_lens.append(wl)

            if ws_dyn:
                ws_effect = wave_effect_value(synth)
                ws_rate = synth.rate_divider & 0xFF
                ws_speed = synth.speed & 0xFF
                ws_pars = [int(x) & 0xFF for x in synth.params[:4]]
                ws_global = 1 if synth.global_effect else 0
                w2 = synth.wave_indices[1]
                ws_wave2 = w2 if 0 <= w2 < len(module.wavetables) else 0

                # Furnace scales each source wavetable to the instrument's
                # synth width and 0..15 height. Emit every module wavetable
                # because WAVE macros and 10xx can select any index.
            # The pointer array is indexed by the raw wave macro value, so
            # keep one entry per module wavetable. Unused entries point at
            # the first selected wave.
            f.write(".addr ")
            for m in range(len(module.wavetables)):
                if ws_dyn:
                    f.write("ws_dummy_brr")
                else:
                    f.write("ins"+str(i)+"W"+str(m if m in used_waves else used_waves[0]))
                if m == (len(module.wavetables)-1):
                    f.write("\n")
                else:
                    f.write(", ")

            if not ws_dyn:
                l = []
                for k in range(wl):
                    fp = (k/(wl-1))*127
                    l.append(math.floor(fp))
                for m in used_waves:
                    o = []
                    for p in range(len(l)>>4):
                        o.append(0xb0)
                        for q in range(8):
                            o.append((all_wavs[m][l[p*16+q*2]]<<4)|all_wavs[m][l[p*16+q*2+1]])
                    o[-9] = 0xb3
                    o = str(o)[1:-1]
                    if o in pre_waves:
                        f.write("ins"+str(i)+"W"+str(m)+" = "+pre_waves[o]+"\n")
                    else:
                        f.write("ins"+str(i)+"W"+str(m)+":\n.byte "+o+"\n")
                        pre_waves[o] = "ins"+str(i)+"W"+str(m)
            if ws_dyn:
                raw_labels = {}
                for m in used_waves:
                    key = (m, wl)
                    if key not in pre_raw:
                        raw = scaled_wave(m, wl)
                        label = "ins"+str(i)+"R"+str(m)
                        f.write(label+":\n.byte " + ", ".join(str(v) for v in raw) + "\n")
                        pre_raw[key] = label
                    raw_labels[m] = pre_raw[key]
                default_raw = raw_labels[used_waves[0]]
                f.write("ins"+str(i)+"WaveRaw:\n")
                f.write(".addr " + ", ".join(raw_labels.get(m, default_raw) for m in range(len(module.wavetables))) + "\n")
            use_wave = 1
        break

    if not use_wave:
        wav_lens.append(16)
    if wave_synth_used and not ws_dyn:
        f.write("ins"+str(i)+"WaveRaw:\n")
        f.write(".addr ")
        for m in range(len(module.wavetables)):
            f.write("ws_zero_raw")
            if m == (len(module.wavetables)-1):
                f.write("\n")
            else:
                f.write(", ")
    default_waves.append(default_wave)
    ws_dyn_flags.append(ws_dyn)
    ws_effects.append(ws_effect)
    ws_rates.append(ws_rate)
    ws_speeds.append(ws_speed)
    ws_p1.append(ws_pars[0])
    ws_p2.append(ws_pars[1])
    ws_p3.append(ws_pars[2])
    ws_p4.append(ws_pars[3])
    ws_globals.append(ws_global)
    ws_wave2s.append(ws_wave2)

    a = filter(
        lambda x: (
            type(x) == InsFeatureSNES
        ), features
    )
    adsrMode = 0
    env_bytes = None
    for j in a:
        if j.use_env:
            adsr = 0x8000
            adsr |= (j.envelope.a&15)<<8
            adsr |= (j.envelope.d&7)<<12
            adsr |= (j.envelope.s&7)<<5
            if j.sus == SNESSusMode.DIRECT:
                adsr |= (j.envelope.r&31)
            else:
                adsr |= (j.d2&31)
            env_bytes = [(adsr>>8)&0xff, adsr&0xff]
            if j.sus == SNESSusMode.SUS_WITH_REL:
                adsrMode = 1
                env_bytes.append(((j.envelope.s&7)<<5)|(j.envelope.r&31))
            elif j.sus == SNESSusMode.SUS_WITH_DEC:
                adsrMode = 2
                env_bytes.append(0x80|(j.envelope.r&31))
            elif j.sus == SNESSusMode.SUS_WITH_EXP:
                adsrMode = 2
                env_bytes.append(0xa0|(j.envelope.r&31))
        else:
            adsrMode = 3
            # The gain register packs the mode into bits 7-5 and the level
            # (direct, 0-127) or rate (increase/decrease, 0-31) below it.
            gain_mode = int(j.gain_mode.value)
            if gain_mode == 0:
                gain_value = j.gain & 0x7f
            else:
                gain_value = (gain_mode << 5) | (j.gain & 0x1f)
            env_bytes = [0, 0, gain_value]
        break
    if env_bytes is None:
        env_bytes = [255, 224]
    env_text = ", ".join(str(value) for value in env_bytes)
    if env_text in env_dups:
        f.write("ins"+str(i)+"E = "+env_dups[env_text]+"\n")
    else:
        f.write("ins"+str(i)+"E:\n.byte "+env_text+"\n")
        env_dups[env_text] = "ins"+str(i)+"E"
    adsrModes.append(adsrMode|(use_wave*32))

    a = filter(
        lambda x: (
            type(x) == InsFeatureMacro
        ), features
    )
    arp = [128,0xFF,0xFF]
    duty = [default_wave, 0xFF, 0xFF]
    vol = [0x7F,0xFF,0xFF]
    special = [0xFF,0xFF]
    gain = [0xFF,0xFF]
    noise = [0xFF,0xFF]
    panl = [0xFF,0xFF]
    panr = [0xFF,0xFF]
    macros = []
    for j in a:
        macros = j.macros
    hasRelTotal = [0,0,0,0,0,0,0,0]
    has_noise.append(0)
    for j in macros:
        kind = j.kind
        if kind == MacroCode.VOL:
            spd_v = max(1, min(255, int(j.speed)))
            vol = []
            loop = 0xff
            loop2 = 0
            hasRel = 0
            for k in j.data:
                if k == MacroItem.LOOP:
                    loop = loop2
                elif k == MacroItem.RELEASE:
                    vol.append(0xFF)
                    vol.append(loop)
                    relV.append(len(vol))
                    hasRel = 1
                else:
                    loop2 = len(vol)
                    vol.append(k&127)
            if hasRel == 0:
                relV.append(len(vol))
            hasRelTotal[0] = 1
            vol.append(0xFF)
            vol.append(loop)
        if kind == MacroCode.ARP:
            spd_a = max(1, min(255, int(j.speed)))
            arp = []
            loop = 0xff
            hasRel = 0
            oldlen = 0
            if j.data[-1] == MacroItem.LOOP:
                arr = [MacroItem.LOOP, j.data[-2]]
                j.data = j.data[:-2] + arr
            for k in j.data:
                if k == MacroItem.LOOP:
                    loop = oldlen
                elif k == MacroItem.RELEASE:
                    arp.append(0xFF)
                    arp.append(loop)
                    relA.append(len(arp))
                    oldlen = max(len(arp),0)
                    hasRel = 1
                elif (k>>30) > 0:
                    arp.append(0xFE)
                    k = abs(k^(1<<30))
                    k = max(min(k,95),0)
                    arp.append(k%120)
                    oldlen = max(len(arp),0)
                else:
                    if k < 0:
                        arp.append((k%120)-120+128)
                    else:
                        arp.append((k%120)+128)
                    oldlen = max(len(arp),0)
            if hasRel == 0:
                relA.append(len(arp))
            hasRelTotal[1] = 1
            arp.append(0xFF)
            arp.append(loop)
        if kind == MacroCode.WAVE:
            spd_d = max(1, min(255, int(j.speed)))
            duty = []
            loop = 0xff
            loop2 = 0
            hasRel = 0
            for k in j.data:
                if k == MacroItem.LOOP:
                    loop = loop2
                elif k == MacroItem.RELEASE:
                    duty.append(0xFF)
                    duty.append(loop)
                    relD.append(len(duty))
                    hasRel = 1
                else:
                    loop2 = len(duty)
                    duty.append(k)
            if hasRel == 0:
                relD.append(len(duty))
            hasRelTotal[2] = 1
            duty.append(0xFF)
            duty.append(loop)
        if kind == MacroCode.EX1:
            spd_s = max(1, min(255, int(j.speed)))
            special = []
            loop = 0xff
            loop2 = 0
            hasRel = 0
            for k in j.data:
                if k == MacroItem.LOOP:
                    loop = loop2
                elif k == MacroItem.RELEASE:
                    special.append(0xFF)
                    special.append(loop)
                    relS.append(len(special))
                    hasRel = 1
                else:
                    loop2 = len(special)
                    special.append(k&31)
            if hasRel == 0:
                relS.append(len(special))
            hasRelTotal[3] = 1
            special.append(0xFF)
            special.append(loop)
        if kind == MacroCode.EX2:
            spd_g = max(1, min(255, int(j.speed)))
            gain = []
            loop = 0xff
            loop2 = 0
            hasRel = 0
            for k in j.data:
                if k == MacroItem.LOOP:
                    loop = loop2
                elif k == MacroItem.RELEASE:
                    gain.append(0xFF)
                    gain.append(loop)
                    relG.append(len(gain))
                    hasRel = 1
                else:
                    loop2 = len(gain)
                    gain.append(k & 0xFF)
            if hasRel == 0:
                relG.append(len(gain))
            hasRelTotal[7] = 1
            gain.append(0xFF)
            gain.append(loop)
        if kind == MacroCode.PAN_L:
            spd_pl = max(1, min(255, int(j.speed)))
            panl = []
            loop = 0xff
            loop2 = 0
            hasRel = 0
            for k in j.data:
                if k == MacroItem.LOOP:
                    loop = loop2
                elif k == MacroItem.RELEASE:
                    panl.append(0xFF)
                    panl.append(loop)
                    relPL.append(len(panl))
                    hasRel = 1
                else:
                    loop2 = len(panl)
                    panl.append(k&127)
            if hasRel == 0:
                relPL.append(len(panl))
            hasRelTotal[5] = 1
            panl.append(0xFF)
            panl.append(loop)
        if kind == MacroCode.PAN_R:
            spd_pr = max(1, min(255, int(j.speed)))
            panr = []
            loop = 0xff
            loop2 = 0
            hasRel = 0
            for k in j.data:
                if k == MacroItem.LOOP:
                    loop = loop2
                elif k == MacroItem.RELEASE:
                    panr.append(0xFF)
                    panr.append(loop)
                    relPR.append(len(panr))
                    hasRel = 1
                else:
                    loop2 = len(panr)
                    panr.append(k&127)
            if hasRel == 0:
                relPR.append(len(panr))
            hasRelTotal[6] = 1
            panr.append(0xFF)
            panr.append(loop)
        if kind == MacroCode.DUTY:
            spd_n = max(1, min(255, int(j.speed)))
            noise = []
            loop = 0xff
            loop2 = 0
            hasRel = 0
            for k in j.data:
                if k == MacroItem.LOOP:
                    loop = loop2
                elif k == MacroItem.RELEASE:
                    noise.append(0xFF)
                    noise.append(loop)
                    relS.append(len(noise))
                    hasRel = 1
                else:
                    loop2 = len(noise)
                    noise.append(k&31)
            if hasRel == 0:
                relS.append(len(noise))
            hasRelTotal[4] = 1
            noise.append(0xFF)
            noise.append(loop)
            has_noise[-1] = 1

    if hasRelTotal[0] == 0:
        relV.append(0)
    if hasRelTotal[1] == 0:
        relA.append(0)
    if hasRelTotal[2] == 0:
        relD.append(0)
    if hasRelTotal[3] == 0:
        relS.append(0)
    if hasRelTotal[4] == 0:
        relN.append(0)
    if hasRelTotal[5] == 0:
        relPL.append(0)
    if hasRelTotal[6] == 0:
        relPR.append(0)
    if hasRelTotal[7] == 0:
        relG.append(0)
    spdV.append(spd_v)
    spdA.append(spd_a)
    spdD.append(spd_d)
    spdS.append(spd_s)
    spdG.append(spd_g)
    spdPL.append(spd_pl)
    spdPR.append(spd_pr)
    spdN.append(spd_n)
    vol = str(vol)[1:-1]
    duty = str(duty)[1:-1]
    arp = str(arp)[1:-1]
    special = str(special)[1:-1]
    gain = str(gain)[1:-1]
    noise = str(noise)[1:-1]
    panl = str(panl)[1:-1]
    panr = str(panr)[1:-1]

    f.write(".if MACRO_ARP\n")
    arp_key = ("A", arp)
    if arp_key in dups:
        f.write("ins"+str(i)+"A = "+dups[arp_key]+"\n")
    else:
        f.write("ins"+str(i)+"A:\n")
        f.write(".byte "+arp+"\n")
        dups[arp_key] = "ins"+str(i)+"A"
    f.write(".endif\n")

    f.write(".if MACRO_WAVE\n")
    duty_key = ("D", duty)
    if duty_key in dups:
        f.write("ins"+str(i)+"D = "+dups[duty_key]+"\n")
    else:
        f.write("ins"+str(i)+"D:\n")
        f.write(".byte "+duty+"\n")
        dups[duty_key] = "ins"+str(i)+"D"
    f.write(".endif\n")

    f.write(".if MACRO_VOL\n")
    vol_key = ("V", vol)
    if vol_key in dups:
        f.write("ins"+str(i)+"V = "+dups[vol_key]+"\n")
    else:
        f.write("ins"+str(i)+"V:\n")
        f.write(".byte "+vol+"\n")
        dups[vol_key] = "ins"+str(i)+"V"
    f.write(".endif\n")

    f.write(".if MACRO_SPEC\n")
    special_key = ("S", special)
    if special_key in dups:
        f.write("ins"+str(i)+"S = "+dups[special_key]+"\n")
    else:
        f.write("ins"+str(i)+"S:\n")
        f.write(".byte "+special+"\n")
        dups[special_key] = "ins"+str(i)+"S"
    f.write(".endif\n")

    f.write(".if MACRO_NOISE\n")
    noise_key = ("N", noise)
    if noise_key in dups:
        f.write("ins"+str(i)+"N = "+dups[noise_key]+"\n")
    else:
        f.write("ins"+str(i)+"N:\n")
        f.write(".byte "+noise+"\n")
        dups[noise_key] = "ins"+str(i)+"N"
    f.write(".endif\n")

    f.write(".if MACRO_GAIN\n")
    gain_key = ("G", gain)
    if gain_key in dups:
        f.write("ins"+str(i)+"G = "+dups[gain_key]+"\n")
    else:
        f.write("ins"+str(i)+"G:\n")
        f.write(".byte "+gain+"\n")
        dups[gain_key] = "ins"+str(i)+"G"
    f.write(".endif\n")

    if pan_used:
        panl_key = ("PL", panl)
        if panl_key in dups:
            f.write("ins"+str(i)+"PL = "+dups[panl_key]+"\n")
        else:
            f.write("ins"+str(i)+"PL:\n")
            f.write(".byte "+panl+"\n")
            dups[panl_key] = "ins"+str(i)+"PL"

        panr_key = ("PR", panr)
        if panr_key in dups:
            f.write("ins"+str(i)+"PR = "+dups[panr_key]+"\n")
        else:
            f.write("ins"+str(i)+"PR:\n")
            f.write(".byte "+panr+"\n")
            dups[panr_key] = "ins"+str(i)+"PR"

relV = str(relV)[1:-1]
relD = str(relD)[1:-1]
relA = str(relA)[1:-1]
relS = str(relS)[1:-1]
relPL = str(relPL)[1:-1]
relPR = str(relPR)[1:-1]
relG = str(relG)[1:-1]
f.write(".if MACRO_ARP\n")
f.write("insArel:\n")
f.write(".byte "+relA+"\n")
f.write(".endif\n")
f.write(".if MACRO_WAVE\n")
f.write("insDrel:\n")
f.write(".byte "+relD+"\n")
f.write(".endif\n")
f.write(".if MACRO_VOL\n")
f.write("insVrel:\n")
f.write(".byte "+relV+"\n")
f.write(".endif\n")
f.write(".if MACRO_SPEC\n")
f.write("insSrel:\n")
f.write(".byte "+relS+"\n")
f.write(".endif\n")
f.write(".if MACRO_GAIN\n")
f.write("insGrel:\n")
f.write(".byte "+relG+"\n")
f.write(".endif\n")
if pan_used:
    f.write("insPLrel:\n")
    f.write(".byte "+relPL+"\n")
    f.write("insPRrel:\n")
    f.write(".byte "+relPR+"\n")

if macro_speed_used:
    f.write(".if MACRO_VOL\n")
    f.write("insVspd:\n.byte " + ", ".join(str(v) for v in spdV) + "\n")
    f.write(".endif\n")
    f.write(".if MACRO_ARP\n")
    f.write("insAspd:\n.byte " + ", ".join(str(v) for v in spdA) + "\n")
    f.write(".endif\n")
    f.write(".if MACRO_WAVE\n")
    f.write("insDspd:\n.byte " + ", ".join(str(v) for v in spdD) + "\n")
    f.write(".endif\n")
    f.write(".if MACRO_SPEC\n")
    f.write("insSspd:\n.byte " + ", ".join(str(v) for v in spdS) + "\n")
    f.write(".endif\n")
    f.write(".if MACRO_GAIN\n")
    f.write("insGspd:\n.byte " + ", ".join(str(v) for v in spdG) + "\n")
    f.write(".endif\n")
    if pan_used:
        f.write("insPLspd:\n.byte " + ", ".join(str(v) for v in spdPL) + "\n")
        f.write("insPRspd:\n.byte " + ", ".join(str(v) for v in spdPR) + "\n")
    f.write(".if MACRO_NOISE\n")
    f.write("insNspd:\n.byte " + ", ".join(str(v) for v in spdN) + "\n")
    f.write(".endif\n")

for i in range(chnum):
    order = module.subsongs[subsong].order[i]
    f.write("order"+str(i)+"len = "+str(len(order))+"\n")
    f.write("order"+str(i)+"L:\n")
    f.write(".byte ")
    for o in range(len(order)):
        f.write("<(patCH"+str(i)+"N"+str(order[o])+"-1)")
        if o == len(order)-1:
            f.write("\n")
        else:
            f.write(", ")
    f.write("order"+str(i)+"H:\n")
    f.write(".byte ")
    for o in range(len(order)):
        f.write(">(patCH"+str(i)+"N"+str(order[o])+"-1)")
        if o == len(order)-1:
            f.write("\n")
        else:
            f.write(", ")

def build_sample_map(ins):
    """
    Turn a Furnace sample map into compact runs.

    The driver note numbering uses C-0 = 0; Furnace stores maps with
    C-(-5) = 0, so converter note n reads map entry n+60. Notes without
    a map entry fall back to the instrument's default sample.

    Each run is (sample, freq delta, last converter note) and occupies
    three bytes in the generated SPC instead of the old per-note pair of
    120-byte tables.
    """
    amiga = None
    for feature in ins.features:
        if type(feature) == InsFeatureAmiga:
            amiga = feature
            break
    if amiga is None:
        return [], 0

    default_sample = amiga.init_sample
    if default_sample < 0 or default_sample >= len(module.samples) or default_sample > 255:
        default_sample = 0
    if not amiga.use_note_map:
        return [], default_sample

    runs = []
    current = None
    for conv_note in range(96):
        furnace_note = conv_note + 60
        entry = amiga.sample_map[furnace_note]
        sample = entry.sample_index
        if sample < 0 or sample == 65535 or sample >= len(module.samples) or sample > 255:
            if current is not None:
                runs.append(current)
                current = None
            continue
        delta = int(entry.freq) - furnace_note
        delta = max(-128, min(127, delta))
        if (current is not None and current[2] == sample and
                current[3] == delta and current[1] == conv_note - 1):
            current = (current[0], conv_note, sample, delta)
        else:
            if current is not None:
                runs.append(current)
            current = (conv_note, conv_note, sample, delta)
    if current is not None:
        runs.append(current)
    return runs, default_sample


sample_map_dups = {}
for i in range(len(module.instruments)):
    runs, default_sample = build_sample_map(module.instruments[i])
    lines = ".byte "+str(len(runs))+", "+str(default_sample)+"\n"
    for start_note, end_note, sample, delta in runs:
        lines += ".byte "+str(start_note+NOTE_BASE)+", "+str(end_note+NOTE_BASE)+", "+str(sample)+", "+str(delta & 0xff)+"\n"
    if lines in sample_map_dups:
        f.write("ins"+str(i)+"SM = "+sample_map_dups[lines]+"\n")
    else:
        f.write("ins"+str(i)+"SM:\n"+lines)
        sample_map_dups[lines] = "ins"+str(i)+"SM"

f.write("insPCMIL:\n")
f.write(".lobytes ")
for i in range(len(module.instruments)):
    f.write("ins"+str(i)+"SM")
    if i == len(module.instruments)-1:
        f.write("\n")
    else:
        f.write(", ")
f.write("insPCMIH:\n")
f.write(".hibytes ")
for i in range(len(module.instruments)):
    f.write("ins"+str(i)+"SM")
    if i == len(module.instruments)-1:
        f.write("\n")
    else:
        f.write(", ")

pattern_dups = {}
for i in range(chnum):
    order = module.subsongs[subsong].order[i]
    avail_patterns = filter(
        lambda x: (
            x.channel == i and
            x.subsong == subsong
        ),
        module.patterns
    )
    for p in avail_patterns:
        patnum = p.index
        pat_raw, ed_rows, _ = conv_pattern(p)
        pat_data, pat_starts, pat_origins = comp(pat_raw)
        if ed_rows:
            patch_ed_skips(pat_data, pat_starts, pat_origins, ed_rows)
        else:
            pat_data, _ = compress_loops(pat_data, pat_starts)
        g = str(pat_data)[1:-1]
        label = "patCH"+str(i)+"N"+str(patnum)
        if g in pattern_dups:
            f.write(label+" = "+pattern_dups[g]+"\n")
        else:
            f.write(label+":\n")
            f.write(".byte "+g+"\n")
            pattern_dups[g] = label

g = open("src/sampledir.s","w")
f.write("sample_data_start:\n")
for i in range(len(module.samples)):
    sample = [int(j) for j in list(module.samples[i].data)]
    start = 0
    end = max(len(sample),1)
    loop = end-1
    loope = len(module.samples[i].data)-9
    sample[loope] |= 1
    if module.samples[i].meta.loop_start != 4294967295:
        loop = int((module.samples[i].meta.loop_start/16)*9)
        sample[loope] |= 2
    #print(i,loop,loope,len(module.samples[i].data))
    g.write(".addr "+"sample"+str(i)+", "+"sample"+str(i)+"+"+str(loop)+"\n")
    f.write(".res 15-(*&15),0\n")
    f.write("sample"+str(i)+":\n.byte "+str(sample)[1:-1]+"\n")  
g.close()
f.write("sample_data_end:\n")

cnote = 440 * (2**(float(12*4-69-0.5)/12.0))
anote = 16
print(cnote,anote)
f.write("insPCMRL:\n")
if not module.samples:
    f.write(".byte 0\n")
else:
    f.write(".lobytes ")
for i in range(len(module.samples)):
    sr = module.samples[i].meta.sample_rate
    print(i,sr)
    sr = int((sr/cnote)*anote)
    f.write(str(sr))
    if i == len(module.samples)-1:
        f.write("\n")
    else:
        f.write(", ")

f.write("insPCMRH:\n")
if not module.samples:
    f.write(".byte 0\n")
else:
    f.write(".hibytes ")
for i in range(len(module.samples)):
    sr = module.samples[i].meta.sample_rate
    sr = int((sr/cnote)*anote)
    f.write(str(sr))
    if i == len(module.samples)-1:
        f.write("\n")
    else:
        f.write(", ")

f.write("insM:\n")
f.write(".byte ")
for i in range(len(adsrModes)):
    f.write(str(adsrModes[i]))
    if i == len(adsrModes)-1:
        f.write("\n")
    else:
        f.write(", ")

f.write(".if WAVE_DEFAULT\n")
f.write("insWD:\n")
f.write(".byte " + ", ".join(str(w) for w in default_waves) + "\n")
f.write(".endif\n")

f.write("insWL:\n")
f.write(".lobytes ")
for i in range(len(module.instruments)):
    f.write("ins"+str(i)+"W")
    if i == len(module.instruments)-1:
        f.write("\n")
    else:
        f.write(", ")

f.write("insWH:\n")
f.write(".hibytes ")
for i in range(len(module.instruments)):
    f.write("ins"+str(i)+"W")
    if i == len(module.instruments)-1:
        f.write("\n")
    else:
        f.write(", ")


f.write("insWLen:\n")
f.write(".byte ")
for i in range(len(wav_lens)):
    f.write(str((wav_lens[i]>>4)-1))
    if i == len(wav_lens)-1:
        f.write("\n")
    else:
        f.write(", ")

f.write(".if WAVE_SYNTH\n")
f.write("insWSDyn:\n.byte " + ", ".join(str(v) for v in ws_dyn_flags) + "\n")
f.write("insWSEffect:\n.byte " + ", ".join(str(v) for v in ws_effects) + "\n")
f.write("insWSRate:\n.byte " + ", ".join(str(v) for v in ws_rates) + "\n")
f.write("insWSSpeed:\n.byte " + ", ".join(str(v) for v in ws_speeds) + "\n")
f.write("insWSP1:\n.byte " + ", ".join(str(v) for v in ws_p1) + "\n")
f.write("insWSP2:\n.byte " + ", ".join(str(v) for v in ws_p2) + "\n")
f.write("insWSP3:\n.byte " + ", ".join(str(v) for v in ws_p3) + "\n")
f.write("insWSP4:\n.byte " + ", ".join(str(v) for v in ws_p4) + "\n")
f.write("insWSGlobal:\n.byte " + ", ".join(str(v) for v in ws_globals) + "\n")
f.write("insWSWave2:\n.byte " + ", ".join(str(v) for v in ws_wave2s) + "\n")
f.write("insWRL:\n.lobytes " + ", ".join("ins"+str(i)+"WaveRaw" for i in range(len(module.instruments))) + "\n")
f.write("insWRH:\n.hibytes " + ", ".join("ins"+str(i)+"WaveRaw" for i in range(len(module.instruments))) + "\n")
f.write(".endif\n")

if wave_synth_used:
    f.write("ws_brr_ptrs:\n.addr ")
    for _ch, _off in enumerate(ws_brr_offsets):
        f.write("ws_buf+" + str(_off))
        f.write("\n" if _ch == chnum - 1 else ", ")
    f.write("ws_out_ptrs:\n.addr ")
    for _ch, _off in enumerate(ws_out_offsets):
        f.write("ws_out+" + str(_off))
        f.write("\n" if _ch == chnum - 1 else ", ")

f.write(".if MACRO_NOISE\n")
f.write("insNhas:\n")
f.write(".byte ")
for i in range(len(has_noise)):
    f.write(str(has_noise[i]))
    if i == len(has_noise)-1:
        f.write("\n")
    else:
        f.write(", ")
f.write(".endif\n")


f.close()

tuning = module.meta.tuning
note_table_len = 98 + NOTE_BASE
f = open("src/note_lo.bin","wb")
for i in range(note_table_len):
    freq = tuning * (2**(float(i-NOTE_BASE-57)/12.0))
    f.write(bytearray([int(freq)&0xff]))
f.close()
f = open("src/note_hi.bin","wb")
for i in range(note_table_len):
    freq = tuning * (2**(float(i-NOTE_BASE-57)/12.0))
    f.write(bytearray([(int(freq)>>8)&0xff]))
f.close()
