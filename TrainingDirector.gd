extends Node
## BetterTraining 陪练导演：接管对手三人的全部行动。
## 所有移动、起跳、冲刺、传球/空摘、扣球都走玩家真实接口与真实物理，
## 不改球的数值、不替玩家出手、不读原版 AI 的概率判断。

signal attack_launched(player, atk_type)
signal touch_issued(player, kind, info)
signal director_error(message)

const ATK_NORMAL := 1
const ATK_KILL := 2
const DIG_DEFEND := 0
const DIG_ATK := 1

var active := false
var trainee = null
var opponents: Array = []
var team = null
var team_dir := -1.0
var side := 1.0

var difficulty := "normal"
var line_pref := "random"

var _traj: Script

var _incoming_active := false
var _receiver = null
var _setter = null
var _attacker = null
var _pass_x := 0.0
var _attack_x := 0.0
var _debug := false
var _last_error_log_ms := 0


func _ready() -> void:
	_traj = load(get_script().resource_path.get_base_dir().path_join("Trajectory.gd"))
	_debug = OS.get_environment("CV_BT_DEBUG") == "1"


func setup(p_trainee, p_opponents: Array, p_team, cfg: Dictionary) -> void:
	trainee = p_trainee
	opponents = []
	for p in p_opponents:
		opponents.append(p)
	team = p_team
	team_dir = float(p_team.team_dir)
	side = -team_dir
	difficulty = str(cfg.get("difficulty", "normal"))
	line_pref = str(cfg.get("line", "random"))
	reset_for_round()
	active = true


func stop() -> void:
	active = false
	_incoming_active = false
	_receiver = null
	_setter = null
	_attacker = null
	for p in opponents:
		if is_instance_valid(p):
			p.move_dir = 0


func reset_for_round() -> void:
	_incoming_active = false
	_receiver = null
	_setter = null
	_attacker = null
	_pass_x = 0.0
	_attack_x = 0.0


func tick(_delta: float) -> void:
	if not active:
		return
	if Game.is_stop:
		return
	var ball = RoundManager.ball
	if ball == null or trainee == null or not is_instance_valid(trainee):
		return
	if not _players_valid():
		return

	_ensure_arms_down()

	if bool(ball.disable) or bool(ball.is_falled):
		_idle_formation()
		return

	var bt := _our_touches(ball)
	if bt == 1:
		_incoming_active = false
		_do_set(ball)
	elif bt == 2:
		_incoming_active = false
		_do_attack(ball)
	elif bt >= 3:
		_incoming_active = false
		_idle_formation()
	else:
		if _heading_to_us(ball):
			_do_receive(ball)
		else:
			_incoming_active = false
			_idle_formation()


func _players_valid() -> bool:
	for p in opponents:
		if p == null or not is_instance_valid(p):
			return false
	return true


func _ensure_arms_down() -> void:
	for p in opponents:
		if is_instance_valid(p):
			p.is_defend = false
			p.block_state = false


func _our_touches(ball) -> int:
	if ball.belonging == team and ball.atker != null:
		return int(ball.hit_times)
	return 0


func _clamp_own(x: float, lo: float, hi: float) -> float:
	return side * clampf(side * x, lo, hi)


func _clamp_player_side(x: float, lo: float, hi: float) -> float:
	# trainee 的半场（team1）在 side 的反侧
	var t1 := -side
	return t1 * clampf(t1 * x, lo, hi)


func _heading_to_us(ball) -> bool:
	if ball.global_position.x * side > 0.0:
		return true
	var tx: float = _predict_landing_x(ball)
	if not is_nan(tx) and tx * side > 10.0:
		return true
	if float(ball.target_position.global_position.x) * side > 10.0 and ball.velocity.length() > 30.0:
		return true
	return false


func _predict_landing_x(ball) -> float:
	var pred = _traj.predict_ball(ball)
	if pred.is_empty():
		return NAN
	if bool(pred.get("hit_net", false)):
		return NAN
	return float(pred.get("landing_x", NAN))


func _move_to(p, target_x: float, allow_dash: bool = true) -> void:
	if p == null or not is_instance_valid(p):
		return
	var diff: float = target_x - p.global_position.x
	if absf(diff) <= 8.0:
		p.move_dir = 0
	else:
		p.move_dir = 1 if diff > 0.0 else -1
	if allow_dash and absf(diff) > 190.0 and p.is_on_floor() and p.can_dash and not p.is_hit:
		p.dash(Vector2(1.0 if diff > 0.0 else -1.0, 0.0))


func _home_x(p) -> float:
	return side * float(p.default_pos)


func _idle_formation() -> void:
	for p in opponents:
		if is_instance_valid(p):
			_move_to(p, _home_x(p), true)


func _move_others_home(exclude: Array) -> void:
	for p in opponents:
		if not is_instance_valid(p):
			continue
		if p in exclude:
			continue
		_move_to(p, _home_x(p), true)


func _do_receive(ball) -> void:
	var pred = _traj.predict_ball(ball)
	var tx: float = NAN
	if not pred.is_empty() and not bool(pred.get("hit_net", false)):
		tx = float(pred.get("landing_x", NAN))
	var px: float = tx if (not is_nan(tx) and tx * side > 0.0) else float(ball.global_position.x)
	px = _clamp_own(px, 30.0, 860.0)

	if not _incoming_active:
		_incoming_active = true
		_pick_roles(px)
	else:
		# 落点预测变化较大时换更近的接应
		if _receiver != null and is_instance_valid(_receiver):
			if not (_receiver.is_in_atk_area and _receiver.is_ball_in_area):
				var better = _best_receiver(px)
				if better != null and better != _receiver:
					var d_cur: float = absf(_receiver.global_position.x - px)
					var d_new: float = absf(better.global_position.x - px)
					if d_new + 90.0 < d_cur:
						_receiver = better
						_assign_others()

	_update_targets(px)
	if _receiver != null and is_instance_valid(_receiver):
		_move_to(_receiver, px, true)
	if _setter != null and is_instance_valid(_setter):
		_move_to(_setter, _pass_x, true)
	if _attacker != null and is_instance_valid(_attacker):
		_move_to(_attacker, _attack_x, true)
	_move_others_home([_receiver, _setter, _attacker])

	if _receiver == null or not is_instance_valid(_receiver):
		return
	if _receiver.is_in_atk_area and _receiver.is_ball_in_area and not _receiver.is_hit and not _receiver.is_dig_cd:
		_first_touch(ball)


func _pick_roles(px: float) -> void:
	var best = _best_receiver(px)
	_receiver = best
	_assign_others()


func _best_receiver(px: float):
	var best = null
	var best_score := INF
	for p in opponents:
		if p == null or not is_instance_valid(p):
			continue
		var t_seek: float = absf(p.global_position.x - px) / maxf(float(p.move_speed), 1.0)
		# 二传稍让给其他人，保留组织职责；差距明显时仍由二传接
		if str(p.player_name) == "SecondAtker":
			t_seek += 0.035
		if t_seek < best_score:
			best_score = t_seek
			best = p
	return best


func _assign_others() -> void:
	var rest: Array = []
	for p in opponents:
		if p != _receiver:
			rest.append(p)
	rest.sort_custom(func(a, b):
		var ao: int = int(a.set_ball_order)
		var bo: int = int(b.set_ball_order)
		if ao != bo:
			return ao > bo
		var aset: bool = str(a.player_name) == "SecondAtker"
		var bset: bool = str(b.player_name) == "SecondAtker"
		if aset != bset:
			return aset
		return absf(a.global_position.x) < absf(b.global_position.x)
	)
	_setter = rest[0] if rest.size() > 0 else null
	_attacker = rest[1] if rest.size() > 1 else (rest[0] if rest.size() > 0 else null)


func _update_targets(px: float) -> void:
	_pass_x = _clamp_own(px + team_dir * 220.0, 140.0, 780.0)
	_attack_x = _clamp_own(_pass_x + team_dir * 120.0, 80.0, 620.0)


func _first_touch(ball) -> void:
	var res: Dictionary = _traj.solve_custom_dig(
		ball.global_position, ball.velocity, ball.shooter != null,
		float(_receiver.final_set_force), team_dir, _pass_x,
		{"desired_peak": 200.0, "min_peak": 120.0, "max_time": 3.4, "min_x": 25.0, "max_x": 880.0}
	)
	if bool(res.get("ok", false)):
		var dir: Vector2 = res["dir"]
		var length: float = float(res["length"])
		_receiver.dig_rpc(DIG_DEFEND, false, dir, length)
	else:
		_receiver.dig_rpc(DIG_ATK)
		_report_error("first_touch_solver_failed")
		if _debug:
			print("[BT-Director] first touch solver failed pos=", ball.global_position, " vel=", ball.velocity, " target=", _pass_x, " px=", _pass_x + team_dir * 220.0, " res=", res)
	emit_signal("touch_issued", _receiver, "first_touch", res)
	if _debug:
		print("[BT-Director] first touch ", _receiver.player_name, " target=", _pass_x, " res=", res)


func _do_set(ball) -> void:
	var last_toucher = ball.atker
	if _setter == null or not is_instance_valid(_setter) or _setter == last_toucher or _setter.is_hit:
		_choose_emergency_setter(last_toucher)
	if _attacker == null or not is_instance_valid(_attacker) or _attacker == last_toucher or _attacker == _setter or _attacker.is_hit:
		_choose_attacker(last_toucher)
	if _setter == null:
		return

	var pred = _traj.predict_ball(ball)
	var tx: float = NAN
	if not pred.is_empty() and not bool(pred.get("hit_net", false)):
		tx = float(pred.get("landing_x", NAN))
	var px: float = tx if not is_nan(tx) else float(ball.target_position.global_position.x)
	px = _clamp_own(px, 25.0, 860.0)

	# 若已排出的一传落点离二传太远，及时换更近的队员组织
	var t_left: float = float(pred.get("landing_time", 1.0))
	if not is_nan(tx):
		var dist: float = absf(_setter.global_position.x - px)
		var need_t: float = dist / maxf(float(_setter.move_speed), 1.0)
		if need_t > t_left + 0.28:
			var alt = _nearest_available(px, [last_toucher])
			if alt != null and alt != _setter:
				_setter = alt
				_choose_attacker_avoiding([last_toucher, _setter])
	_move_to(_setter, px, true)
	if _attacker != null and is_instance_valid(_attacker):
		_move_to(_attacker, _attack_x, true)
	_move_others_home([_setter, _attacker, _receiver])

	if _setter.is_in_atk_area and _setter.is_ball_in_area and not _setter.is_hit and not _setter.is_dig_cd:
		_second_touch(ball)


func _second_touch(ball) -> void:
	var target_x: float = _attack_x
	if _attacker != null and is_instance_valid(_attacker):
		# 让球落到攻手附近，而不是让攻手追着球跑
		target_x = _clamp_own(_attacker.global_position.x, 80.0, 620.0)
	var res: Dictionary = _traj.solve_custom_dig(
		ball.global_position, ball.velocity, ball.shooter != null,
		float(_setter.final_set_force), team_dir, target_x,
		{"desired_peak": 310.0, "min_peak": 220.0, "max_time": 2.1, "min_x": 60.0, "max_x": 800.0}
	)
	if bool(res.get("ok", false)):
		var dir: Vector2 = res["dir"]
		var length: float = float(res["length"])
		_setter.dig_rpc(DIG_DEFEND, false, dir, length)
	else:
		_setter.dig_rpc(DIG_ATK)
		_report_error("second_touch_solver_failed")
	_attack_x = target_x
	emit_signal("touch_issued", _setter, "set", res)
	if _debug:
		print("[BT-Director] set ", _setter.player_name, " target=", target_x, " res=", res)


func _choose_emergency_setter(last_toucher) -> void:
	var best = null
	var best_score := -INF
	for p in opponents:
		if p == last_toucher or p == null or not is_instance_valid(p) or p.is_hit:
			continue
		var score: float = float(p.set_ball_order) * 10.0
		if str(p.player_name) == "SecondAtker":
			score += 5.0
		if p == _receiver:
			score -= 1.0
		if score > best_score:
			best_score = score
			best = p
	_setter = best
	if _attacker == _setter or _attacker == null or not is_instance_valid(_attacker) or _attacker == last_toucher:
		_choose_attacker(last_toucher)


func _nearest_available(px: float, exclude: Array):
	var best = null
	var best_t := INF
	for p in opponents:
		if p == null or not is_instance_valid(p) or p.is_hit:
			continue
		if p in exclude:
			continue
		var t: float = absf(p.global_position.x - px) / maxf(float(p.move_speed), 1.0)
		if t < best_t:
			best_t = t
			best = p
	return best


func _choose_attacker(last_toucher) -> void:
	var best = null
	var best_score := -INF
	for p in opponents:
		if p == null or not is_instance_valid(p) or p == last_toucher or p.is_hit or p == _setter:
			continue
		var score: float = float(p.spike_order) * 10.0
		if str(p.player_name) == "SubAtker":
			score += 3.0
		if p != _receiver:
			score += 1.0
		if score > best_score:
			best_score = score
			best = p
	if best == null:
		for p in opponents:
			if p != null and is_instance_valid(p) and p != last_toucher and not p.is_hit and p != _setter:
				best = p
				break
	_attacker = best


func _choose_attacker_avoiding(exclude: Array) -> void:
	var best = null
	var best_score := -INF
	for p in opponents:
		if p == null or not is_instance_valid(p) or p.is_hit:
			continue
		if p in exclude:
			continue
		var score: float = float(p.spike_order) * 10.0
		if str(p.player_name) == "SubAtker":
			score += 3.0
		if score > best_score:
			best_score = score
			best = p
	_attacker = best


func _do_attack(ball) -> void:
	var last_toucher = ball.atker
	if _attacker == null or not is_instance_valid(_attacker) or _attacker == last_toucher or _attacker == _setter or _attacker.is_hit:
		_choose_attacker(last_toucher)
	if _attacker == null:
		return
	var attacker = _attacker

	var pred = _traj.predict_ball(ball)
	var tx: float = NAN
	if not pred.is_empty() and not bool(pred.get("hit_net", false)):
		tx = float(pred.get("landing_x", NAN))
	if is_nan(tx):
		tx = float(ball.target_position.global_position.x)
	var px: float = _clamp_own(tx, 30.0, 860.0)

	_move_to(attacker, px, false)
	_move_others_home([attacker])

	var ball_above: float = attacker.global_position.y - ball.global_position.y

	if attacker.is_on_floor():
		if absf(attacker.global_position.x - px) < 120.0 \
				and ball_above > 80.0 and ball_above < attacker.jump_force / 2000.0 \
				and ball.velocity.y > -260.0 and ball.force_arr.is_empty():
			if attacker.can_dash:
				attacker.dash(Vector2(team_dir, 0.0))
			var factor: float = clampf(ball_above / (attacker.jump_force / 10000.0), 0.25, 1.0)
			attacker.jump(attacker.jump_force * factor)
	else:
		if attacker.can_dash and ball_above < 380.0 and attacker.velocity.x * team_dir < 260.0:
			attacker.dash(Vector2(team_dir, 0.0))

	if not attacker.animation_player.is_playing() and attacker.can_spike and not attacker.is_hit \
			and float(attacker.ball_dis) <= 155.0:
		_perform_attack(attacker, ball)


func _perform_attack(attacker, ball) -> void:
	var trainee_x: float = float(trainee.global_position.x)
	var desired: float = _desired_target_x(trainee_x)
	var blocking: bool = _trainee_blocking(ball)
	if _debug:
		print("[BT-Director] attack start ", attacker.player_name, " pos=", attacker.global_position, " vel=", attacker.velocity, " force=", attacker.final_spike_force, " ball=", ball.global_position, " bvel=", ball.velocity, " trainee_x=", trainee_x, " blocking=", blocking)
	# 目标落点若太深，球到落点时会因阻力掉到 2000 以下；逐步往网前收，
	# 或太靠前玩家来不及就位时，向两边搜索最近的可练落点。
	var toward_net: float = -team_dir
	var offsets: Array = [0.0, 90.0, -90.0, 180.0, -180.0, 270.0, -270.0, 360.0, -360.0, 450.0, -450.0]
	for off in offsets:
		var delta: float = float(off)
		var target: float = _clamp_player_side(desired + toward_net * float(delta), 70.0, 860.0)
		var depth: float = absf(target)
		var try_kill: bool = false
		if not blocking and line_pref != "deep" and difficulty != "easy":
			if line_pref == "near" or depth <= 470.0:
				try_kill = true
		if try_kill:
			var kill_sol: Dictionary = _traj.solve_spike(attacker, ball, target, "kill", _attack_opts("kill"))
			if bool(kill_sol.get("ok", false)) and _custom_spike_valid(attacker, ball, kill_sol, trainee_x):
				if _debug:
					print("[BT-Director] attack CUSTOM-KILL want=", desired, " target=", target, " sol=", kill_sol)
				attacker.atk_rpc(0, Vector2(kill_sol["dir"]))
				return
		var flat_sol: Dictionary = _traj.solve_spike(attacker, ball, target, "flat", _attack_opts("flat"))
		var flat_valid: bool = bool(flat_sol.get("ok", false)) and _custom_spike_valid(attacker, ball, flat_sol, trainee_x)
		if flat_valid:
			if _debug:
				print("[BT-Director] attack CUSTOM-FLAT want=", desired, " target=", target, " sol=", flat_sol)
			attacker.atk_rpc(0, Vector2(flat_sol["dir"]))
			return
		elif _debug:
			print("[BT-Director] flat candidate failed want=", desired, " target=", target, " ok=", flat_sol.get("ok", false), " lx=", flat_sol.get("landing_x", "?"), " spd=", flat_sol.get("landing_speed", "?"), " angle=", flat_sol.get("angle", "?"), " peak=", flat_sol.get("peak", "?"), " time=", flat_sol.get("time", "?"))
	# 保底：真实平扣（AtkType.Normal），保证球往对面场内走
	if _debug:
		print("[BT-Director] attack fallback NORMAL want=", desired)
	attacker.atk_rpc(ATK_NORMAL)


func _attack_opts(style: String) -> Dictionary:
	var opts := {"duration": 2.4}
	if style == "flat":
		if difficulty == "easy":
			opts["prefer_speed"] = 2160.0
			opts["time_weight"] = 1.2
			opts["want_angle"] = 8.0
		elif difficulty == "normal":
			opts["prefer_speed"] = 2360.0
			opts["time_weight"] = 2.2
			opts["want_angle"] = 4.0
		else:
			opts["prefer_speed"] = 2850.0
			opts["time_weight"] = 4.0
			opts["want_angle"] = -2.0
	else:
		opts["duration"] = 2.2
		opts["prefer_speed"] = 2500.0 if difficulty != "hard" else 3200.0
		opts["time_weight"] = 3.0
		opts["want_angle"] = -56.0
	return opts


func _custom_spike_valid(attacker, ball, sol: Dictionary, trainee_x: float) -> bool:
	if not bool(sol.get("ok", false)):
		return false
	var samples: Array = []
	var res: Dictionary = _traj.predict_spike_custom(attacker, ball, Vector2(sol["dir"]), {"duration": 2.4, "samples": samples})
	var reach: float = float(trainee.base_atk_range) + 19.9
	return bool(_traj.parry_window_ok(res, samples, trainee_x, reach, team_dir))


func _desired_target_x(trainee_x: float) -> float:
	var t1 := -side
	var deep: float = t1 * 700.0
	var mid: float = t1 * 420.0
	var near: float = t1 * 180.0
	var chase: float = _clamp_player_side(trainee_x, 60.0, 840.0)
	match line_pref:
		"deep":
			return deep
		"mid":
			return mid
		"near":
			return near
		"chase":
			return chase
		_:
			var roll: float = randf()
			if difficulty == "easy":
				if roll < 0.6:
					return chase
				if roll < 0.85:
					return mid
				return deep
			elif difficulty == "normal":
				if roll < 0.3:
					return chase
				if roll < 0.55:
					return mid
				if roll < 0.8:
					return deep
				return near
			else:
				if roll < 0.25:
					return chase
				if roll < 0.5:
					return mid
				if roll < 0.75:
					return deep
				return near


func _trainee_blocking(ball) -> bool:
	if trainee == null or not is_instance_valid(trainee):
		return false
	if not trainee.is_defend:
		return false
	# 在网前起跳、手臂举高（is_block）才算有效拦网
	if absf(trainee.global_position.x) > 280.0:
		return false
	if trainee.is_on_floor():
		return false
	return bool(trainee.is_block)


func _report_error(message: String) -> void:
	var now: int = Time.get_ticks_msec()
	if now - _last_error_log_ms < 800:
		return
	_last_error_log_ms = now
	if _debug:
		print("[BT-Director] ", message)
	emit_signal("director_error", message)
