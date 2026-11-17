extends AudioStreamPlayer3D
## The sound of the Sun: an artist's rumble, played from the Sun's centre in
## 3-D (in VR it comes from where the Sun is and swells as you approach).
## Space is silent; this is decoration, loosely after the sonified
## oscillations of helioseismology (the Sun rings like a bell at periods of
## minutes, which sped up becomes a deep hum).
##
## Made once at startup on a worker thread, no audio file: a seamless loop of
##   * a deep rumble: white noise band-passed to 32-160 Hz,
##   * slowly beating drones a few tens of hertz apart,
##   * a gusting roar in the mid range, like a huge fire (and audible on
##     small headset speakers, which cannot play the deep part),
## each with whole numbers of cycles over the loop, so it repeats without a
## click; the noise parts are cross-faded from the loop's end into its start.

const RATE := 22050
const SECONDS := 16.0
const FADE := 1.0                           ## seconds of cross-fade at the loop point

var _task := -1
var _wav: AudioStreamWAV
var _level := 1.0


func _init() -> void:
	name = "SunSound"
	attenuation_model = AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE
	unit_size = 6.0
	max_db = 0.0
	panning_strength = 1.0
	doppler_tracking = AudioStreamPlayer3D.DOPPLER_TRACKING_DISABLED
	volume_db = -80.0


func _ready() -> void:
	_task = WorkerThreadPool.add_task(_generate)


func _process(_delta: float) -> void:
	if _task >= 0 and WorkerThreadPool.is_task_completed(_task):
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
		stream = _wav
		play()
		stream_paused = _level <= 0.0


## 0 = silent, 1 = default.
func set_level(v: float) -> void:
	_level = v
	volume_db = linear_to_db(maxf(v, 0.0001)) - 6.0 if v > 0.0 else -80.0
	stream_paused = v <= 0.0


func _generate() -> void:
	var n := int(RATE * SECONDS)
	var extra := int(RATE * FADE)
	var total := n + extra
	var rng := RandomNumberGenerator.new()
	rng.seed = 1919
	var rumble := PackedFloat32Array()
	var roar := PackedFloat32Array()
	rumble.resize(total)
	roar.resize(total)
	var brown := 0.0
	var lp1 := 0.0
	var lp2 := 0.0
	var hp := 0.0
	var bp_lo := 0.0
	var bp_hi := 0.0
	var gust := 0.0
	var gust_target := 0.5
	var a_lp := 1.0 - exp(-TAU * 160.0 / RATE)     # one-pole low-pass at 160 Hz
	var a_hp := 1.0 - exp(-TAU * 32.0 / RATE)      # ... and high-pass at 32 Hz (below is felt, not heard)
	var a_bl := 1.0 - exp(-TAU * 180.0 / RATE)     # band: 180 ...
	var a_bh := 1.0 - exp(-TAU * 900.0 / RATE)     # ... 900 Hz
	var a_g := 1.0 - exp(-TAU * 0.7 / RATE)        # gusts change over ~1/4 s
	for i in total:
		var w := rng.randf_range(-1.0, 1.0)
		# Deep rumble: white noise, two low-pass stages (160 Hz) and two
		# high-pass stages (32 Hz): a band of rumble the ear can hear.
		lp1 += a_lp * (w - lp1)
		lp2 += a_lp * (lp1 - lp2)
		hp += a_hp * (lp2 - hp)
		var h1 := lp2 - hp
		brown += a_hp * (h1 - brown)
		rumble[i] = (h1 - brown) * 9.0
		bp_hi += a_bh * (w - bp_hi)
		bp_lo += a_bl * (bp_hi - bp_lo)
		if i % 2205 == 0:
			gust_target = rng.randf_range(0.15, 1.0)
		gust += a_g * (gust_target - gust)
		roar[i] = (bp_hi - bp_lo) * gust * gust * 3.0
	# Seamless noise: the samples past the loop end fade into its start.
	for i in extra:
		var f := float(i) / extra
		rumble[i] = rumble[i] * f + rumble[n + i] * (1.0 - f)
		roar[i] = roar[i] * f + roar[n + i] * (1.0 - f)
	var out := PackedFloat32Array()
	out.resize(n)
	var peak := 1e-6
	for i in n:
		var t := float(i) / RATE
		# Whole numbers of cycles in SECONDS: frequencies k / SECONDS.
		var drone := 0.55 * sin(TAU * (880.0 / SECONDS) * t) + 0.35 * sin(TAU * (1322.0 / SECONDS) * t) \
				+ 0.25 * sin(TAU * (1762.0 / SECONDS) * t)
		var breathe := 0.65 + 0.35 * sin(TAU * (2.0 / SECONDS) * t) * sin(TAU * (3.0 / SECONDS) * t + 1.0)
		var beat := 0.8 + 0.2 * sin(TAU * (5.0 / SECONDS) * t)
		var v := rumble[i] * 2.2 * breathe + drone * 0.12 * beat + roar[i] * 2.6 * (1.2 - 0.4 * breathe)
		out[i] = v
		peak = maxf(peak, absf(v))
	var bytes := PackedByteArray()
	bytes.resize(n * 2)
	var g := 0.85 / peak
	for i in n:
		bytes.encode_s16(i * 2, int(clampf(out[i] * g, -1.0, 1.0) * 32767.0))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = RATE
	wav.stereo = false
	wav.data = bytes
	wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
	wav.loop_begin = 0
	wav.loop_end = n
	_wav = wav
