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
## 0.73 后排规则：BT 的 3 人队只用前排球员承担网口攻/拦；后排留在安全区防守/传球。
const BACK_ROW_SAFE_X := 110.0

var active := false
var trainee = null
var opponents: Array = []
var team = null
var team_dir := -1.0
var side := 1.0

var difficulty := "normal"
var line_pref := "random"
var match_mode := false

var _traj: Script

var _incoming_active := false
var _receiver = null
var _setter = null
var _attacker = null
var _pass_x := 0.0
var _attack_x := 0.0
var _debug := false
var _last_error_log_ms := 0
var _pred_cache_physics := -1
var _pred_cache: Dictionary = {}
var _sync_wait_frames := 0
var _plan_attacker = null
var _plan_atker = null
var _plan_hit_times := -1
var _plan_dir := Vector2.ZERO
var _plan_ready := false
var _attack_done := false
var _plan_style := "flat"
var _plan_target := 0.0
var _plan_net_y := 0.0

# 连续链条状态：最近一次我方触球/对方触球、拦回标记、第二触决策。
var _last_bt := -1
var _first_touch_time := 0.0
var _first_touch_kind := "ground"
var _quick_pass := false
var _second_atk_mode := false
var _blocker = null
var _block_active := false
var _opp_blocked_us := false
var _we_attacked := false
var _first_touch_was_service := false
var _pending_serve_receive := false
var _serve_recv_toggle := false
var _round_first_receive_done := false
var _first_touch_air_count := 0
var _first_touch_total := 0
var _receive_px := 420.0
var _quick_x := 0.0
# 默认用“球下落到 -480 高度时的 x”作为触球站位；BT_BLEND 可设 0~1 用旧插值做 A/B。
var _blend_override := -1.0
var _last_touch_x := 0.0
# 反应延迟（公平性）：原版 AI 每次触球后 0.6s reaction_times 才允许二传/扣球/接发；
# BT 之前没有这个计时，二触/出手比炼狱快。默认 0.6 对齐原版；BT_REACTION 可覆盖做 A/B。
var _reaction_time := 0.6
var _react_ready_frame := 0
var _react_key := ""
var _parry_player = null
var _parry_frame := 0
var _parry_cd_until := 0
var _parry_enabled := false
# 第一触直接用攻击动作（补扣/慢球直攻/探头）：不是 dig；等待到拍击窗口内按 atk。
var _ft_attack_mode := ""
var _ft_attack_frame := 0
var _ft_attack_enabled := false
var _updash_enabled := true
var _early_jump_done := false
var _early_jump_x := 0.0
var _early_jump_enabled := true
var _jump_above_limit := 0.0
var _setter_touch_frame := -1
var _early_after_enabled := false
var _cover_player = null
var _main_attack_mode := false
var _setter_atk_prob := 0.0
var _setter_attack_pending := false
var _early_jump_lead := 0.5
# 发球策略：match_mode 下由 director 接管 T2 发球（BT_SERVE=1）；默认 false 回退原版 service。
var _bt_serve := false
var _serve_tick_frame := 0
var _serve_tossed := false
var _serve_jumped := false


## 0.72.10 完美拦网成功后的 0.6s dig 锁；旧版无此方法时恒为 false。
func _dig_locked(ball) -> bool:
	return ball != null and is_instance_valid(ball) \
		and ball.has_method("is_perfect_block_dig_locked") \
		and bool(ball.is_perfect_block_dig_locked())


func _ready() -> void:
	_traj = load(get_script().resource_path.get_base_dir().path_join("Trajectory.gd"))
	_debug = OS.get_environment("CV_BT_DEBUG") == "1"
	var bs := OS.get_environment("BT_BLEND")
	if bs != "":
		_blend_override = float(bs)
	var rs := OS.get_environment("BT_REACTION")
	if rs != "":
		_reaction_time = float(rs)
	# 弹反默认开启：已收窄到“接应在近网 |x|<=280、球 h 70–260、ball |x|<=300、进拍击区才按”，
	# official54 打开后 BT 3-1（T2 99 / T1 91）；BT_PARRY=0 可关闭做 A/B。
	_parry_enabled = OS.get_environment("BT_PARRY") != "0"
	_bt_serve = OS.get_environment("BT_SERVE") == "1"
	# 补扣/慢球直攻/探头默认开启：收窄条件 + 第一触专用 press 窗口/轨迹后，official55 打开拿到 3-0。
	_ft_attack_enabled = OS.get_environment("BT_FT_ATK") != "0"
	# 默认不用 up_dash：保留 can_dash 给扣球前一刻的 dash_team（冲刺扣）。
	# 训练：spike dash 24 次、出球中位 3995→4647、触球点 -460→-343；official52 3-0（25-17/25-15/25-11）。
	# 需要旧高度打法时 BT_UPDASH=1 可恢复。
	_updash_enabled = OS.get_environment("BT_UPDASH") == "1"
	var ej := OS.get_environment("BT_EARLY_LEAD")
	if ej != "":
		_early_jump_lead = float(ej)
	# 提前起跳（二段跳）默认关闭：多组时机（t_left 1.7/0.75/0.5、二传拍击区触发）在训练里
	# 触球点能到 -430~-529，但 official57/58/59 全部 0-3（T2 34/44/39）；先用无 up-dash 的
	# 冲刺扣（official52 3-0、54 3-1、55 3-0、56 2-3）。加了 BT_EARLY_JUMP=1 可继续做 A/B。
	_early_jump_enabled = OS.get_environment("BT_EARLY_JUMP") == "1"
	_early_after_enabled = OS.get_environment("BT_EARLY_AFTER") == "1"
	# 主攻参与实验（BT_MAIN_ATK=1）：Sub 守深区接发、Main 第三触；默认关闭，
	# 因为默认打开时 setter→Main 的第三触失配很多（训练 sys 27），先保留稳定接发分配。
	_main_attack_mode = OS.get_environment("BT_MAIN_ATK") == "1"
	var sa_prob := OS.get_environment("BT_SETTER_ATK")
	if not sa_prob.is_empty():
		_setter_atk_prob = clampf(float(sa_prob), 0.0, 1.0)
	var ja := OS.get_environment("BT_JUMP_ABOVE")
	if ja != "":
		_jump_above_limit = float(ja)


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
	match_mode = bool(cfg.get("match_mode", false))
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
	_plan_attacker = null
	_plan_atker = null
	_plan_hit_times = -1
	_plan_dir = Vector2.ZERO
	_plan_ready = false
	_attack_done = false
	_plan_style = "flat"
	_plan_target = 0.0
	_plan_net_y = 0.0
	_last_bt = -1
	_first_touch_time = 0.0
	_first_touch_kind = "ground"
	_quick_pass = false
	_second_atk_mode = false
	_last_touch_x = 0.0
	_blocker = null
	_block_active = false
	_opp_blocked_us = false
	_we_attacked = false
	_first_touch_was_service = false
	_pending_serve_receive = false
	_round_first_receive_done = false
	_react_ready_frame = 0
	_react_key = ""
	_parry_player = null
	_parry_frame = 0
	_parry_cd_until = 0
	_ft_attack_mode = ""
	_ft_attack_frame = 0
	_early_jump_done = false
	_early_jump_x = 0.0
	_setter_touch_frame = -1
	_cover_player = null
	_setter_attack_pending = false
	_serve_tossed = false
	_serve_jumped = false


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
	if _serve_tick(ball):
		return

	# 每次触球重置反应计时（原版 ball.hit_times 变化触发 start_react；过网/持球方变化不重置）。
	var rkey: String = "%d|%d" % [
		int(ball.hit_times),
		(int(ball.atker.get_instance_id()) if ball.atker != null and is_instance_valid(ball.atker) else 0),
	]
	if rkey != _react_key:
		_react_key = rkey
		_react_ready_frame = Engine.get_physics_frames() + int(round(_reaction_time * 60.0))
		if _debug:
			print("[BT-React] reset frame=", Engine.get_physics_frames(), " ready=", _react_ready_frame, " hit=", ball.hit_times, " atker=", (ball.atker.player_name if ball.atker != null else "null"), " react=", _reaction_time)

	_update_defend(ball)

	# 原版 AI 触球后会在空中下冲快速落地，这里一并保留。
	for p in opponents:
		if is_instance_valid(p) and p.is_hit and not p.is_on_floor() and p.can_dash:
			p.dash(Vector2(0.0, 1.0))

	# 我方刚触过球、但发球阶段 atker_setter 还在等一帧同步 belonging：
	# 这期间绝不能再让第二个人去触球（否则会出现多人抢着空摘、接发混乱）。
	if ball.atker != null and is_instance_valid(ball.atker) and ball.atker.team == team and ball.belonging != team:
		_sync_wait_frames += 1
		if _sync_wait_frames < 40:
			return
	else:
		_sync_wait_frames = 0

	if bool(ball.disable) or bool(ball.is_falled):
		_idle_formation()
		return

	var bt := _our_touches(ball)
	if bt == 0 and _last_bt != 0:
		_second_atk_mode = false
		_attack_done = false
		_quick_pass = false
		# 我方刚扣过、对方用拦网触球（hit_times 归零）把球挡回来：
		# 这是“补扣/拦回球”链条，不是普通的对方进攻。
		if _we_attacked and ball.atker != null and is_instance_valid(ball.atker) \
				and ball.atker.team != team and int(ball.hit_times) == 0 and not bool(ball.is_service):
			_opp_blocked_us = true
		elif ball.atker != null and is_instance_valid(ball.atker) and ball.atker.team != team \
				and int(ball.hit_times) >= 2:
			_opp_blocked_us = false
	if bt == 0 and _last_bt == 0 and _opp_blocked_us and ball.atker != null and is_instance_valid(ball.atker) \
			and ball.atker.team == team:
		_opp_blocked_us = false
	_last_bt = bt
	if _setter_touch_frame < 0 and _setter != null and is_instance_valid(_setter) \
			and ball.atker == _setter and int(ball.hit_times) == 2 and bool(ball.belonging == team):
		_setter_touch_frame = Engine.get_physics_frames()
	if bt >= 1 and _ft_attack_mode != "":
		_ft_attack_mode = ""
	if bt == 1:
		_incoming_active = false
		if _second_atk_mode:
			# 第二触直接进攻（快速二次球/拦回球直接扣）。
			_do_attack(ball)
		else:
			_do_set(ball)
	elif bt == 2:
		_incoming_active = false
		_do_attack(ball)
	elif bt >= 3:
		_incoming_active = false
		_idle_formation()
	else:
		# 拦网手还在空中、球仍在对方半场时保持拦网（官方10 用 _do_defend_pending 让两人提前退防，
		# 结果 T2 17 分 < 官方8 的 18 分；回退到官方8 的网口优先版本）。
		if _block_active and _blocker != null and is_instance_valid(_blocker) and not _blocker.is_on_floor() \
				and float(ball.global_position.x) * side < 20.0:
			_do_block(ball)
		elif _heading_to_us(ball):
			_do_receive(ball)
		elif _should_block(ball):
			_do_block(ball)
		else:
			_incoming_active = false
			_idle_formation()


func _players_valid() -> bool:
	for p in opponents:
		if p == null or not is_instance_valid(p):
			return false
	return true


func _update_defend(ball) -> void:
	# 我方无球权时（对方持球 / 发球飞行中）站在地面的队员张开双臂保护接球，
	# 对应实战里高玩在对方半场有球时约 75%~80% 的地面防守姿态；
	# 球权在我方时收臂，避免自己的手臂碰到本队的一传/二传。
	var defending: bool = ball.belonging != team
	for p in opponents:
		if is_instance_valid(p):
			var blk: bool = _block_active and p == _blocker and defending and not p.is_hit
			p.is_defend = defending and not p.is_hit and (p.is_on_floor() or blk)
			p.block_state = blk and absf(float(ball.global_position.x)) < 520.0


func _our_touches(ball) -> int:
	# 发球飞行中（含我方刚发完球）不算我方触球，避免把发球当成二传/第三触。
	if bool(ball.is_service):
		return 0
	# 只有“最后一触是我方球员”才算我方触球；对手慢球过网后 belonging 可能先变成本方，
	# 但 atker 仍是对手，此时应算 bt=0（第一触），不能进 _do_set。
	if ball.belonging == team and ball.atker != null and is_instance_valid(ball.atker) \
			and ball.atker.team == team:
		return int(ball.hit_times)
	return 0


func _serve_tick(ball) -> bool:
	if not _bt_serve or not match_mode or not bool(ball.is_service):
		return false
	var srv = RoundManager.servicer
	if srv == null or not is_instance_valid(srv) or srv.team != team:
		return false
	if bool(ball.is_service_over) or bool(ball.is_falled):
		return false
	var frame_now: int = Engine.get_physics_frames()
	# 落点策略（回放 319 发球）：深中区为主（距网 400–600 占 77%，中位 542），
	# 不短球、不贴边；先直走 Normal 的自动深区落点（约 540–600），Kill 只做变化项。
	# 注意：原版 rule 要求在界外（web_dis >= self_ground_size）抛球，否则 dig() 会按
	# “界内发球”报错返回；所以先在底线外抛球，再追球进界内起跳（和原版 service 一致）。
	var serve_x: float = side * 807.0
	if bool(ball.disable):
		# 发球前：站在底线外，落地 + reaction 结束后抛球（DIG_ATK = 原版抛球动作）。
		_serve_tossed = false
		_serve_jumped = false
		var base_x: float = side * maxf(1050.0, float(srv.self_ground_size) + 100.0)
		_move_to(srv, base_x, false)
		if srv.is_on_floor() and float(srv.web_dis) >= float(srv.self_ground_size) + 20.0 and srv.is_reaction_over and not _dig_locked(ball):
			# 原版 service() 在抛球前把攻击范围拉到最大，否则抛球后球离开 atk_area，can_spike 永远 false。
			srv.atk_area.range = srv.atk_area.max_range
			srv.dig_rpc(DIG_ATK)
			_serve_tossed = true
			if _debug:
				print("[BT-Serve] toss pos=", srv.global_position, " ball=", ball.global_position, " web=", srv.web_dis)
		return true
	if not _serve_tossed:
		return false
	# 抛球后：跟球、起跳、在可扣到的高点出手（Normal 60% / Kill 40%）。
	_move_to(srv, clampf(float(ball.global_position.x), 40.0, 880.0), false)
	srv.atk_area.range = srv.atk_area.max_range
	if srv.is_on_floor() and not _serve_jumped and float(srv.web_dis) < float(srv.self_ground_size) + 5.0:
		srv.jump(float(srv.jump_force))
		_serve_jumped = true
		if _debug:
			print("[BT-Serve] jump pos=", srv.global_position, " ball=", ball.global_position, " web=", srv.web_dis)
	if _serve_jumped and _debug and frame_now % 6 == 0:
		print("[BT-Serve] air ", srv.player_name, " pos=", srv.global_position, " ball=", ball.global_position, " can_spike=", srv.can_spike, " atk=", srv.can_atk, " spike=", srv.is_in_spike_area, " anim=", srv.animation_player.is_playing(), " vy=", ball.velocity.y)
	if _serve_jumped and srv.can_spike and not srv.animation_player.is_playing() \
			and _can_call_near_net_attack(srv) \
			and -float(ball.global_position.y) > float(Game.web_height) + 60.0 \
			and absf(float(ball.global_position.x) - float(srv.global_position.x)) < 130.0 \
			and float(ball.velocity.y) > -260.0:
		var use_kill: bool = randf() < 0.40
		_serve_tossed = false
		_serve_jumped = false
		if _debug:
			print("[BT-Serve] atk pos=", srv.global_position, " ball=", ball.global_position, " kind=", ("kill" if use_kill else "normal"))
		if use_kill:
			srv.atk_rpc(ATK_KILL)
		else:
			srv.atk_rpc(ATK_NORMAL)
		return true
	return true


func _react_ready() -> bool:
	return _reaction_time <= 0.0 or Engine.get_physics_frames() >= _react_ready_frame


func _clamp_own(x: float, lo: float, hi: float) -> float:
	return side * clampf(side * x, lo, hi)


func _clamp_player_side(x: float, lo: float, hi: float) -> float:
	# trainee 的半场（team1）在 side 的反侧
	var t1 := -side
	return t1 * clampf(t1 * x, lo, hi)


func _heading_to_us(ball) -> bool:
	if ball.global_position.x * side > 0.0:
		return true
	if float(ball.velocity.x) * side <= 15.0:
		# 发球/重扣初速可能先有很小一段反向或零横向，仍要看预测落点。
		var pred0 := _get_pred(ball)
		if not pred0.is_empty() and not bool(pred0.get("hit_net", false)):
			var lx0 = pred0.get("landing_x", NAN)
			if lx0 != null and not is_nan(float(lx0)) and float(lx0) * side > 20.0:
				return true
		return false
	if float(ball.target_position.global_position.x) * side > 10.0 and ball.velocity.length() > 30.0:
		return true
	var pred := _get_pred(ball)
	if not pred.is_empty() and not bool(pred.get("hit_net", false)):
		var lx = pred.get("landing_x", NAN)
		if lx != null and not is_nan(float(lx)) and float(lx) * side > 20.0:
			return true
	return false


func _get_pred(ball) -> Dictionary:
	var frame: int = Engine.get_physics_frames()
	if frame != _pred_cache_physics:
		_pred_cache_physics = frame
		_pred_cache = _traj.predict_ball(ball)
	return _pred_cache


func _predict_landing_x(ball) -> float:
	var pred := _get_pred(ball)
	if pred.is_empty():
		return NAN
	if bool(pred.get("hit_net", false)):
		return NAN
	return float(pred.get("landing_x", NAN))


func _move_to(p, target_x: float, allow_dash: bool = true) -> void:
	if p == null or not is_instance_valid(p):
		return
	if _back_row_rules_on() and team.is_back_row(p):
		# 后排球员不进入贴网“拦网姿态区”，避免 helper/陪练在网口碰到对方高球被吹后排拦网犯规。
		target_x = side * clampf(side * target_x, BACK_ROW_SAFE_X, 870.0)
	var diff: float = target_x - p.global_position.x
	if absf(diff) <= 8.0:
		p.move_dir = 0
	else:
		p.move_dir = 1 if diff > 0.0 else -1
	if allow_dash and absf(diff) > 190.0 and p.is_on_floor() and p.can_dash and not p.is_hit:
		p.dash(Vector2(1.0 if diff > 0.0 else -1.0, 0.0))


func _home_x(p) -> float:
	# 防守站位按角色拉开纵深，而不是全队回到同一条线上。
	var name := str(p.player_name)
	if _main_attack_mode:
		# 主攻参与模式（默认）：Sub 守深区负责第一触（回放 Sub 第一触 72%），
		# Main 站中场/网前准备第三触，Second 在 260 组织；这样 Sub 接发时 Main 就是第三触攻手。
		if name == "SecondAtker":
			return side * 260.0
		if name == "MainAtker":
			return side * 320.0
		if name == "SubAtker":
			return side * 540.0
		return side * float(p.default_pos)
	if name == "SecondAtker":
		return side * 260.0
	if name == "SubAtker":
		return side * 250.0
	if name == "MainAtker":
		return side * 560.0
	return side * float(p.default_pos)


func _idle_formation() -> void:
	_block_active = false
	if _we_attacked and ball_belongs_us():
		_post_attack_cover([_attacker])
		return
	for p in opponents:
		if is_instance_valid(p):
			# 当前攻手回位不耗 can_dash：把 dash 留给扣球前一刻的冲刺扣。
			_move_to(p, _home_x(p), true)


func ball_belongs_us() -> bool:
	var b = RoundManager.ball
	return b != null and b.belonging == team


## 扣球/拦网后的保护：最近的非攻手/非拦网手去 |x|≈120（拦网人身后），另一人守深。
func _post_attack_cover(exclude: Array) -> void:
	var cover = null
	var best_d := INF
	for p in opponents:
		if p == null or not is_instance_valid(p) or p in exclude or p.is_hit:
			continue
		var d: float = absf(float(p.global_position.x) - side * 120.0)
		if d < best_d:
			best_d = d
			cover = p
	_cover_player = cover
	for p in opponents:
		if p == null or not is_instance_valid(p) or p in exclude:
			continue
		if p == cover:
			# 保护者不耗 can_dash：起跳时还要用 up_dash 提前到空中等拦回球。
			_move_to(p, side * 120.0, false)
		else:
			_move_to(p, _home_x(p), true)


## 保护者提前起跳：回放 own_cover 27 次有起跳的样本里 77.8% 在拦网触球前跳
## （中位提前 46f，提前攻击触球 37f）；起跳后在空中等拦回球，而不是被拦后才跳。
func _cover_jump(attacker) -> void:
	if _cover_player == null or not is_instance_valid(_cover_player):
		return
	if _cover_player == attacker or _cover_player.is_hit or _cover_player.animation_player.is_playing():
		return
	if not _cover_player.is_on_floor() or not _cover_player.jump_cd:
		return
	if absf(float(_cover_player.global_position.x) - side * 120.0) > 150.0:
		return
	_cover_player.jump(float(_cover_player.jump_force))
	if _cover_player.can_dash and not _cover_player.is_hit:
		_cover_player.dash(Vector2(0.0, -1.0))
	if _debug:
		print("[BT-Director] cover pre-jump f=", Engine.get_physics_frames(), " p=", _cover_player.player_name, " x=", _cover_player.global_position.x, " attacker=", (attacker.player_name if attacker != null else "null"))


## 训练与对抗统一：把对方全队（训练 = trainee + 己方两名 helper；对抗 = 炼狱三人）都当对手。
func _opponents() -> Array:
	var arr: Array = []
	if trainee != null and is_instance_valid(trainee) and trainee.team != null:
		for p in trainee.team.players:
			if p != null and is_instance_valid(p):
				arr.append(p)
	if arr.is_empty() and trainee != null and is_instance_valid(trainee):
		arr.append(trainee)
	return arr


func _should_block(ball) -> bool:
	# 对方半场有球、且球不在飞向我们的路上：让拦网手去网口等。
	if ball.belonging == team:
		return false
	if bool(ball.is_service):
		return false
	if float(ball.global_position.x) * side > 40.0:
		return false
	if _heading_to_us(ball):
		return false
	return true


func _pick_blocker() -> void:
	if _blocker != null and is_instance_valid(_blocker):
		return
	var best = null
	var best_score := INF
	for p in opponents:
		if not is_instance_valid(p):
			continue
		if not bool(p.can_block_by_rule()):
			continue
		var score: float = absf(p.global_position.x) * 0.5
		if str(p.player_name) == "SubAtker":
			score -= 260.0
		if score < best_score:
			best_score = score
			best = p
	_blocker = best


func _do_block(ball) -> void:
	_pick_blocker()
	_block_active = true
	if _blocker == null or not is_instance_valid(_blocker):
		_idle_formation()
		return
	_blocker_action(ball)
	# 拦网时先保持旧防守站位（Main 560/Sub 250/Second 260）；保护位另行验证。
	for p in opponents:
		if is_instance_valid(p) and p != _blocker:
			_move_to(p, _home_x(p), true)


func _blocker_action(ball) -> void:
	if _blocker == null or not is_instance_valid(_blocker):
		return
	var bx: float = float(ball.global_position.x)
	var watching: bool = bx * side < -30.0
	# 炼狱数据：T1 拦网触球后位置 x≈-64（被球击退 40+px），起跳前约在原位 x≈-20；
	# BT 站在 +66 被击退到 +108，离网比 T1 远 40px，拦网覆盖不到网口。改站 +24。
	_move_to(_blocker, side * 24.0, true)
	var bp = _blocker
	if bp.is_on_floor():
		# 官方19 无条件起跳 43 分、官方20 加 vy>-300 42 分，均低于官方18（+24 贴网 + 时机触发）
		# 的 50 分；回退到官方18 的时机触发版本。
		var opponent_set: bool = int(ball.hit_times) >= 2
		var near_enough: bool = absf(bx) < 430.0 and float(ball.velocity.x) * side > 20.0
		if watching and near_enough and -float(ball.global_position.y) > float(Game.web_height) + 40.0 \
				and (opponent_set or absf(bx) < 160.0) and bp.jump_cd and not bp.is_hit \
				and absf(bp.global_position.x - side * 24.0) < 90.0:
			# 实测 0.55 力起跳（官方5）把拦网手降到 -300 反而让 T2 得分从 17 回落到 13；
			# 保留满力起跳（官方4 最佳：17 分）。
			bp.jump(float(bp.jump_force))
			if _debug:
				print("[BT-Block] jump pos=", bp.global_position, " ball=", ball.global_position, " hit=", ball.hit_times, " vx=", ball.velocity.x)
	else:
		if bp.can_dash and -float(ball.global_position.y) > 120.0 and float(ball.global_position.y) < float(bp.global_position.y) + 60.0:
			bp.dash(Vector2(0.0, -1.0))


## 对方扣球已出手、球飞向网口但还没过网：拦网手继续起跳，其余两人立刻退防，
## 不等球过网才启动。过网后 tick 会转入完整 _do_receive。
func _do_defend_pending(ball) -> void:
	_block_active = true
	_blocker_action(ball)
	var tx: float = _predict_landing_x(ball)
	if is_nan(tx):
		tx = float(ball.target_position.global_position.x)
	var px: float = tx if (not is_nan(tx) and tx * side > 0.0) else float(ball.global_position.x)
	px = _clamp_own(px, 30.0, 860.0)
	var rec = null
	var rec_score := INF
	for p in opponents:
		if not is_instance_valid(p) or p == _blocker or p.is_hit:
			continue
		var t: float = absf(float(p.global_position.x) - px) / maxf(float(p.move_speed), 1.0)
		if t < rec_score:
			rec_score = t
			rec = p
	if rec != null:
		_move_to(rec, px, true)
	for p in opponents:
		if not is_instance_valid(p) or p == _blocker or p == rec:
			continue
		_move_to(p, _clamp_own(px + side * 260.0, 80.0, 840.0), true)


func _move_others_home(exclude: Array) -> void:
	for p in opponents:
		if not is_instance_valid(p):
			continue
		if p in exclude:
			continue
		_move_to(p, _home_x(p), true)


func _do_receive(ball) -> void:
	_block_active = false
	var tx: float = NAN
	# 发球/重扣初速很快，不能等球进入本方半场再预测：从一开始就用精确落点
	# （每物理帧缓存一次），接发人才来得及提前站到落点上。
	tx = _predict_landing_x(ball)
	if is_nan(tx):
		tx = float(ball.target_position.global_position.x)
	var px: float = tx if (not is_nan(tx) and tx * side > 0.0) else float(ball.global_position.x)
	px = _clamp_own(px, 30.0, 860.0)
	_receive_px = px

	if not _incoming_active:
		_incoming_active = true
		_pending_serve_receive = bool(ball.is_service)
		_setter_attack_pending = randf() < _setter_atk_prob
		_pick_roles(px, bool(ball.is_service))
	else:
		# 落点预测变化较大时换更近的接应
		if _receiver != null and is_instance_valid(_receiver):
			if not _receiver.is_hit and not (_receiver.is_in_atk_area and _receiver.is_ball_in_area):
				var better = _best_receiver(px)
				if better != null and better != _receiver:
					var d_cur: float = absf(_receiver.global_position.x - px)
					var d_new: float = absf(better.global_position.x - px)
					if d_new + 150.0 < d_cur:
						_receiver = better
						_assign_others()

	_update_targets(px)
	if _receiver != null and is_instance_valid(_receiver):
		_move_to(_receiver, px, true)
	if _setter != null and is_instance_valid(_setter):
		_move_to(_setter, _pass_x, true)
	if _attacker != null and is_instance_valid(_attacker):
		# 攻手保留冲刺给空中的上冲（up_dash）；地面只跑位，不提前耗掉 can_dash。
		_move_to(_attacker, _attack_x, false)
	_move_others_home([_receiver, _setter, _attacker])

	if _receiver == null or not is_instance_valid(_receiver):
		return
	var frame_now: int = Engine.get_physics_frames()
	var speed_now: float = float(ball.velocity.length())
	var h_now: float = -float(ball.global_position.y)
	var src_opp: bool = ball.belonging != team and ball.atker != null and is_instance_valid(ball.atker) \
			and ball.atker.team != team and not bool(ball.is_service)

	# 第一触直接用攻击动作：补扣（rebound）/慢球直攻·探头（slow_over）。
	if _ft_attack_mode != "":
		if not bool(ball.is_service) and _attack_done:
			_ft_attack_mode = ""
		elif frame_now - _ft_attack_frame > 60 or h_now < 80.0 or bool(ball.is_falled) \
				or bool(ball.disable) or ball.atker == null or ball.atker.team == team:
			_ft_attack_mode = ""
		else:
			_do_attack(ball)
			return
	if _ft_attack_enabled and not bool(ball.is_service) and src_opp and not _receiver.is_hit \
			and not _receiver.animation_player.is_playing():
		var near_net: bool = absf(float(ball.global_position.x)) < 320.0
		# 补扣：我方攻球被拦回，球高/近网（回放：h264、|x|93、in_speed 661）→ 直接再扣。
		# 收窄：只打高/近网/慢的拦回球；低/远/快的回球走 dig（T1 也不是所有拦回都补扣）。
		# 回放：拦回球下一触 76.8% 在空中的网口附近（|cx|≈144），补扣只对慢回球
		# （n1_in_speed≤1000 时 atk_first 占多数；1500+ 几乎都 dig）；高速回球不能硬补。
		if _opp_blocked_us and h_now >= 80.0 and absf(float(ball.global_position.x)) <= 260.0 \
				and speed_now <= 1000.0 and absf(float(_receiver.global_position.x) - float(ball.global_position.x)) <= 150.0:
			_begin_first_touch_attack(ball, "rebound", _receiver)
			return
		# 慢球直攻/探头：对手慢高球过网（in_speed<1500，h 280–480），等球到网口/我方侧
		# （x*side >= -50）再起跳，不接离网 100+px、h700+ 的远端慢高球（那会来不及起跳）。
		# 攻手不要求是接应：选离预计触球点最近的非最后触球人（Main/Sub 都可以探头）；
		# training 也开，这样你弹反过去的慢高球陪练会用探头/慢球直攻打回来。
		if (not _opp_blocked_us) and speed_now < 1500.0 and h_now >= 330.0 and h_now <= 480.0 \
				and float(ball.global_position.x) * side >= -50.0 \
				and absf(float(ball.global_position.x)) <= 180.0:
			var contact_x: float = _clamp_own(_contact_x_for(ball, 450.0), 60.0, 860.0)
			var cand = _choose_ft_attacker(ball, contact_x)
			if cand != null and absf(float(cand.global_position.x) - contact_x) <= 150.0:
				_begin_first_touch_attack(ball, "slow_over", cand)
				return

	# 弹反留本方（parry_stay）：不再用“提前跳+定时”赌时机，而是在快球进入接应的拍击区
	# 且球高 h≈70–260（网口附近/以下）时直接 atk_rpc(NORMAL)。游戏原生 atk_add_force
	# 会因 ball.shooter 是对手且 speed>2000 走 parry 分支；低触点 + 不跳 → 球被弹起留本方。
	# 高球（h>260）不做（会变成 over_parry，回放胜率仅 8.3%）；快球未进拍击区继续 dig。
	if _parry_enabled and not bool(ball.is_service) and not _opp_blocked_us and src_opp \
			and frame_now >= _parry_cd_until and int(ball.hit_times) >= 2 \
			and _native_parry_allowed(_receiver, ball) and h_now >= 70.0 and h_now <= 260.0 \
			and absf(float(_receiver.global_position.x)) <= 280.0 \
			and absf(float(ball.global_position.x)) <= 300.0 \
			and _can_call_near_net_attack(_receiver) \
			and _receiver.can_spike and _receiver.can_atk and not _receiver.is_hit \
			and not _receiver.animation_player.is_playing():
		_receiver.atk_rpc(ATK_NORMAL)
		_first_touch_kind = "parry"
		_we_attacked = true
		_parry_cd_until = frame_now + 40
		if _debug:
			print("[BT-Director] parry atk ", _receiver.player_name, " frame=", frame_now, " speed=", speed_now, " h=", h_now, " ball=", ball.global_position)
		return
	# 拦回球保护（回放 own_cover：26/46 触球在空中；高速拦回 gap 仅 19–60f，地面张臂够不到）：
	# 我方攻球被拦回时，接应若在拦回球附近且球还在网口高度，先起跳去够空中球（active_air dig）。
	if _opp_blocked_us and _receiver != null and is_instance_valid(_receiver) \
			and _can_call_near_net_attack(_receiver) \
			and _receiver.is_on_floor() and _receiver.jump_cd and not _receiver.is_hit \
			and not _receiver.animation_player.is_playing() \
			and h_now >= 80.0 and h_now <= 420.0 \
			and absf(float(ball.global_position.x) - float(_receiver.global_position.x)) <= 160.0:
		_receiver.jump(float(_receiver.jump_force) * 0.80)
		if _debug:
			print("[BT-Director] block-cover jump f=", frame_now, " p=", _receiver.player_name, " ball=", ball.global_position, " h=", h_now)
	# 原版接发要等 reaction_times（0.6s）；非发球第一触/拦网/parry 原版 Apocalypse 可立即处理。
	if not _receiver.is_hit and _receiver.is_in_atk_area and _receiver.is_ball_in_area and not _receiver.is_dig_cd \
			and (not bool(ball.is_service) or _react_ready()) and not _dig_locked(ball):
		_first_touch(ball)


func _choose_ft_attacker(ball, contact_x: float):
	var best = null
	var best_d := INF
	var fallback = null
	var fallback_d := INF
	for p in opponents:
		if p == null or not is_instance_valid(p) or p.is_hit or p.animation_player.is_playing():
			continue
		if not _can_call_near_net_attack(p):
			continue
		if p == ball.atker or p == _setter:
			continue
		var d: float = absf(float(p.global_position.x) - contact_x)
		if p == _receiver:
			if d < fallback_d:
				fallback_d = d
				fallback = p
			continue
		if d < best_d:
			best_d = d
			best = p
	# 探头/慢球直攻优先让非接应、非二传的网口攻手（Sub/Main）打；接应只作兜底，
	# 避免训练里接应被慢高球拉到深区后由网口二传（spike_force 150 的弱攻手）去探头。
	return best if best != null else fallback


func _begin_first_touch_attack(ball, kind: String, attacker = null) -> void:
	_ft_attack_mode = kind
	_ft_attack_frame = Engine.get_physics_frames()
	var atk = attacker if attacker != null and is_instance_valid(attacker) else _receiver
	if not _can_call_near_net_attack(atk):
		_ft_attack_mode = ""
		return
	_attacker = atk
	_quick_pass = false
	_second_atk_mode = false
	_attack_done = false
	_first_touch_kind = kind
	_first_touch_time = Time.get_ticks_msec() / 1000.0
	_last_touch_x = float(atk.global_position.x)
	if kind == "rebound":
		_opp_blocked_us = false
	if _debug:
		print("[BT-Director] first-touch attack begin kind=", kind, " player=", atk.player_name, " ball=", ball.global_position, " vel=", ball.velocity)
	_do_attack(ball)


func _update_targets(px: float) -> void:
	# 一传落点：离网 220~360 的二传区；攻手按其角色/触点习惯站位，
	# 不再一律把副攻塞到最近的网前。
	_pass_x = _clamp_own(px + team_dir * 220.0, 220.0, 360.0)
	_attack_x = _attack_x_for(_attacker)


func _attack_x_for(p) -> float:
	if p == null or not is_instance_valid(p):
		return _clamp_own(_pass_x + team_dir * 100.0, 180.0, 320.0)
	var name := str(p.player_name)
	if name == "SubAtker":
		# 副攻贴网打：触点离网越近，球过网时越高，才能高过对方网口拦网手。
		return _clamp_own(_pass_x + team_dir * 200.0, 95.0, 170.0)
	if name == "MainAtker":
		return _clamp_own(_pass_x + team_dir * 60.0, 220.0, 380.0)
	return _clamp_own(_pass_x + team_dir * 120.0, 160.0, 260.0)


func _pick_roles(px: float, is_serve: bool = false) -> void:
	# 训练模式保持“副攻接发→主攻扣 / 主攻接发→副攻扣”的轮换；
	# 对抗模式接近回放接发分配：Sub 在可及范围内优先接发（回放 72%），Main 守深区，
	# 这样 Sub 接发时 Main 也能成为第三触攻手（回放 Main 攻击占比 42%）。
	_receiver = _best_receiver(px)
	_assign_others()


func _best_receiver(px: float):
	# 默认（旧配置，official62/63 3-2 的接发分配）：Main 守深区、Second 辅助、Sub 留给强攻。
	# BT_MAIN_ATK=1 时改用回放式接发分配（Sub 优先接发，Sub 接发时 Main 成为第三触攻手）。
	if not _main_attack_mode:
		var old_best = null
		var old_score := INF
		for p in opponents:
			if p == null or not is_instance_valid(p):
				continue
			var t_old: float = absf(p.global_position.x - px) / maxf(float(p.move_speed), 1.0)
			var nm := str(p.player_name)
			if nm == "SubAtker":
				t_old += 0.15
			elif nm == "SecondAtker":
				t_old += 0.03
			else:
				t_old -= 0.02
			if t_old < old_score:
				old_score = t_old
				old_best = p
		return old_best
	# 回放第一触分配：Sub 72% / Main 14% / Second 14%。旧实现把 Sub 排最后（+0.15），
	# 导致 Main/Second 接发、Sub 永远扣球（Main 几乎不参与第三触）。
	var eta := {}
	var best = null
	var best_eta := INF
	var sub_p = null
	var sec_p = null
	for p in opponents:
		if p == null or not is_instance_valid(p):
			continue
		var t: float = absf(p.global_position.x - px) / maxf(float(p.move_speed), 1.0)
		eta[p] = t
		if t < best_eta:
			best_eta = t
			best = p
		if str(p.player_name) == "SubAtker":
			sub_p = p
		elif str(p.player_name) == "SecondAtker":
			sec_p = p
	if sub_p != null and float(eta.get(sub_p, INF)) <= best_eta + 0.18:
		return sub_p
	if sec_p != null and float(eta.get(sec_p, INF)) <= best_eta + 0.06:
		return sec_p
	return best


func _assign_others() -> void:
	var rest: Array = []
	for p in opponents:
		if p != _receiver:
			rest.append(p)
	_setter = null
	_attacker = null
	if rest.is_empty():
		return
	if rest.size() == 1:
		_attacker = rest[0]
		return
	if _back_row_rules_on():
		_assign_others_back_row(rest)
		return
	# 二传优先 SecondAtker；它不接球时固定由它组织。
	for p in rest:
		if str(p.player_name) == "SecondAtker":
			_setter = p
			break
	if _setter != null:
		for p in rest:
			if p != _setter:
				_attacker = p
				break
	else:
		# 二传在接一传：主攻/副攻都能当攻手，副攻略优先，但不再固定。
		var main_p = null
		var sub_p = null
		for p in rest:
			if str(p.player_name) == "MainAtker":
				main_p = p
			elif str(p.player_name) == "SubAtker":
				sub_p = p
		if main_p != null and sub_p != null:
			if randf() < (0.55 if _main_attack_mode else 0.82):
				_attacker = sub_p
				_setter = main_p
			else:
				_attacker = main_p
				_setter = sub_p
		else:
			_setter = rest[0]
			_attacker = rest[1]
	if _attacker == _receiver:
		_attacker = _setter


func _back_row_rules_on() -> bool:
	return team != null and team.back_row_size() > 0


## 0.73 后排球员跳起后不能在前场区扣球；有 back_row_count 时 BT 只让前排球员当网口攻手。
func _can_call_near_net_attack(p) -> bool:
	if p == null or not is_instance_valid(p):
		return false
	if not _back_row_rules_on():
		return true
	return bool(p.can_block_by_rule())


func _native_parry_min_speed() -> float:
	# 0.73.2+ Player.PARRY_MIN_BALL_SPEED=2000；0.73.1 旧阈值=1500。从实际脚本常量探测，不直接引用旧版不存在的常量。
	var sample = null
	if _receiver != null and is_instance_valid(_receiver):
		sample = _receiver
	elif trainee != null and is_instance_valid(trainee):
		sample = trainee
	elif not opponents.is_empty() and is_instance_valid(opponents[0]):
		sample = opponents[0]
	if sample != null:
		var scr = sample.get_script()
		if scr != null:
			var constants: Dictionary = scr.get_script_constant_map()
			if constants.has("PARRY_MIN_BALL_SPEED"):
				return float(constants["PARRY_MIN_BALL_SPEED"])
	return 1500.0


func _native_parry_allowed(p, ball) -> bool:
	if p == null or not is_instance_valid(p) or ball == null or not is_instance_valid(ball):
		return false
	if p.has_method("is_parry_ball"):
		if not bool(p.is_parry_ball(ball)):
			return false
		if p.has_method("is_parry_forbidden") and bool(p.is_parry_forbidden(ball)):
			return false
		return true
	# 0.73.1 及更早：旧判定为对手击球且球速 > 1500，无弹反禁区。
	return ball.shooter != null and is_instance_valid(ball.shooter) \
			and ball.shooter.team != p.team and float(ball.speed) > 1500.0


func _trainee_zone_forbidden() -> bool:
	if trainee == null or not is_instance_valid(trainee):
		return false
	if not trainee.has_method("is_parry_forbidden"):
		return false
	if trainee.team != null and trainee.team.has_method("is_in_no_parry_zone"):
		return bool(trainee.team.is_in_no_parry_zone(trainee))
	return false


func _assign_others_back_row(rest: Array) -> void:
	# 后排规则下保留一名前排攻手；二传优先从其余人（含后排）选，避免把唯一前排攻手占成二传。
	var fronts: Array = []
	for p in rest:
		if p != null and is_instance_valid(p) and not p.is_hit and _can_call_near_net_attack(p):
			fronts.append(p)
	if fronts.is_empty():
		return
	var best = null
	var best_score := -INF
	for p in fronts:
		var score: float = _attacker_role_weight(p) + randf() * 0.12
		if score > best_score:
			best_score = score
			best = p
	_attacker = best
	_setter = null
	for p in rest:
		if p != _attacker and str(p.player_name) == "SecondAtker":
			_setter = p
			break
	if _setter == null:
		for p in rest:
			if p != _attacker:
				_setter = p
				break


func _ensure_back_row_roles(last_toucher) -> void:
	if not _back_row_rules_on():
		return
	var fronts: Array = []
	for p in opponents:
		if p != null and is_instance_valid(p) and not p.is_hit and p != _receiver \
				and p != last_toucher and _can_call_near_net_attack(p):
			fronts.append(p)
	if fronts.is_empty():
		return
	# 若二传恰好是唯一可用前排攻手，改让后排队友组织，把前排留给第三触。
	if _setter != null and _setter in fronts and fronts.size() == 1:
		var alt = null
		var alt_score := -INF
		for p in opponents:
			if p == null or not is_instance_valid(p) or p == _setter or p.is_hit \
					or p == _receiver or p == last_toucher:
				continue
			var sc: float = float(p.set_ball_order) * 10.0 + randf() * 0.1
			if str(p.player_name) == "SecondAtker":
				sc += 5.0
			if sc > alt_score:
				alt_score = sc
				alt = p
		if alt != null:
			_setter = alt
	var attacker_ok: bool = _attacker != null and is_instance_valid(_attacker) \
			and _attacker != _setter and _attacker != last_toucher and _attacker != _receiver \
			and not _attacker.is_hit and _can_call_near_net_attack(_attacker)
	if attacker_ok:
		return
	_attacker = null
	var best_score := -INF
	for p in fronts:
		if p == _setter:
			continue
		var score: float = _attacker_role_weight(p) + randf() * 0.12
		if score > best_score:
			best_score = score
			_attacker = p


func _first_touch(ball) -> void:
	_first_touch_total += 1
	_early_jump_done = false
	_early_jump_x = 0.0
	_setter_touch_frame = -1
	_cover_player = null
	# 记录第一触者触球瞬间的位置：攻手站位/插值必须用这个固定点，
	# 不能用球.atker 的实时位置（触球后第一触者会跑回站位，位置一直变）。
	_last_touch_x = float(_receiver.global_position.x)
	if not _receiver.is_on_floor():
		_first_touch_air_count += 1
	_first_touch_time = Time.get_ticks_msec() / 1000.0
	_first_touch_kind = "block_rebound" if _opp_blocked_us else "ground"
	_first_touch_was_service = _pending_serve_receive and _first_touch_kind != "block_rebound"
	# 第二触直接进攻（快攻/拦回球）：第一触就把球送到网前攻手点，且弧线压低、缩短飞行时间。
	var quick_prob := 0.0
	if not bool(ball.is_service):
		if _opp_blocked_us:
			quick_prob = 0.78 if difficulty == "hard" else (0.58 if difficulty == "normal" else 0.28)
		elif absf(_receive_px) <= 560.0:
			# T1 数据：第三触 51% 被拦、二触仅 18%；把对手进攻后的第一触尽量改成网前快球，
			# 让第二触在拦网合拢前出手。
			quick_prob = 0.56 if difficulty == "hard" else (0.40 if difficulty == "normal" else 0.16)
	_quick_pass = false
	var target_x: float = _pass_x
	var opts := {"desired_peak": 400.0, "min_peak": 280.0, "max_time": 3.5, "min_x": 25.0, "max_x": 880.0}
	if quick_prob > 0.0 and randf() < quick_prob:
		var last_toucher = ball.atker if ball.atker != null else _receiver
		_quick_x = _clamp_own(_pass_x + team_dir * 80.0, 150.0, 300.0)
		var qa = _choose_quick_attacker(last_toucher)
		if qa != null:
			_attacker = qa
			# 快攻落点直接给攻手自己的近网站位（Sub 95–170），而不是二传区前的 260；
			# 触球点离网越近，同样触球高度下过网点越高，越不容易被网口拦网手封住。
			if str(qa.player_name) == "SubAtker":
				_quick_x = _clamp_own(_pass_x + team_dir * 200.0, 95.0, 170.0)
			else:
				_quick_x = _attack_x_for(qa)
			_attack_x = _quick_x
			target_x = _quick_x
			# 快攻一传也要给攻手留出起跳/挥臂高度：峰值 500 左右，而不是贴网低平。
			opts = {"desired_peak": 590.0, "min_peak": 450.0, "max_time": 3.3, "min_x": 25.0, "max_x": 880.0}
			_quick_pass = true
			# 快攻提前启动：选完 quick 攻手立刻往网前位跑，不等下一帧 _do_set/第一触。
			_move_to(_attacker, _attack_x, true)
	var res: Dictionary = _traj.solve_custom_dig(
		ball.global_position, ball.velocity, ball.shooter != null,
		float(_receiver.final_set_force), team_dir, target_x, opts
	)
	# 一传失败重试：先退回普通一传目标；再试“球靠本方一侧 110px、低弧”的保守一传。
	# 低球/近网/拦回球时原目标（220）常比球还靠网，解算器给不出 400 峰值的弧线。
	if not bool(res.get("ok", false)) and _quick_pass:
		_quick_pass = false
		target_x = _pass_x
		res = _traj.solve_custom_dig(
			ball.global_position, ball.velocity, ball.shooter != null,
			float(_receiver.final_set_force), team_dir, target_x,
			{"desired_peak": 400.0, "min_peak": 280.0, "max_time": 3.5, "min_x": 25.0, "max_x": 880.0}
		)
	if not bool(res.get("ok", false)):
		var alt_x: float = _clamp_own(float(ball.global_position.x) + side * 110.0, 220.0, 360.0)
		var res2: Dictionary = _traj.solve_custom_dig(
			ball.global_position, ball.velocity, ball.shooter != null,
			float(_receiver.final_set_force), team_dir, alt_x,
			{"desired_peak": 330.0, "min_peak": 160.0, "max_time": 3.8, "min_x": 25.0, "max_x": 880.0}
		)
		if bool(res2.get("ok", false)):
			res = res2
			target_x = alt_x
			_pass_x = alt_x
			_quick_pass = false
	if bool(res.get("ok", false)):
		var dir: Vector2 = res["dir"]
		var length: float = float(res["length"])
		_receiver.dig_rpc(DIG_DEFEND, false, dir, length)
	else:
		_quick_pass = false
		# 失败兜底：原地高球（几乎垂直向上），让球落在二传/攻手附近再组织；
		# 旧兜底带 0.15 横向会把球送到 350+ 而二传/攻手不在那，正是“第一触后无人二传、
		# 球直接落地”的 44 分来源（官方14 有 44 分最后触球=T2 dig0）。
		_receiver.dig_rpc(DIG_DEFEND, false, Vector2(side * 0.04, -1.0).normalized(), 0.58)
		_report_error("first_touch_solver_failed")
		if _debug:
			print("[BT-Director] first touch solver failed pos=", ball.global_position, " vel=", ball.velocity, " target=", _pass_x, " res=", res)
	emit_signal("touch_issued", _receiver, "first_touch", res)
	if _debug:
		print("[BT-Director] first touch ", _receiver.player_name, " target=", target_x, " quick=", _quick_pass, " kind=", _first_touch_kind, " air=", not _receiver.is_on_floor(), " res=", res)


func _try_early_jump(ball, t_left: float) -> void:
	if not _early_jump_enabled:
		return
	if _early_jump_done:
		return
	if _attacker == null or not is_instance_valid(_attacker):
		return
	# 回放：Sub 69.4% 在二传触球前起跳（中位提前 26f），起跳→触球 117f；
	# Main/Second 是二传触球后 ~61f 才跳（在 _do_attack 里处理），这里只做 Sub。
	if str(_attacker.player_name) != "SubAtker":
		return
	if _attacker == _setter or _attacker == _receiver or _attacker.is_hit:
		return
	if _attacker.animation_player.is_playing() or not _attacker.is_on_floor() or not _attacker.jump_cd:
		return
	if bool(ball.is_service) or bool(ball.is_falled):
		return
	# 攻手先跑到自己的起跳位；离得太远先跑，不提前跳（避免在远处跳起来够不到球）。
	if absf(float(_attacker.global_position.x) - _attack_x) > 120.0:
		return
	if _setter == null or not is_instance_valid(_setter) or not _react_ready():
		return
	# 预测球还有多久进入二传拍击区；回放 Sub 提前 26f（0.43s）起跳。
	var t_set: float = _time_to_setter_contact(ball)
	# BT 的二传→第三触比 T1 短（Sub 约 46f，T1 83f）；t_set 0.45（约 27f 前）对应
	# 训练 lead≈72f、触球 -434~-484、sys=0；0.65 会跳太早落地（触球掉到 -313）。
	if t_set < 0.0 or t_set > 0.45 or t_set < 0.02:
		return
	_attacker.jump(float(_attacker.jump_force))
	_early_jump_done = true
	_early_jump_x = float(_attacker.global_position.x)
	if _updash_enabled and _attacker.can_dash and not _attacker.is_hit:
		_attacker.dash(Vector2(0.0, -1.0))
	if _debug:
		print("[BT-Director] early jump f=", Engine.get_physics_frames(), " att=", _attacker.player_name, " t_set=", t_set, " x=", _attacker.global_position.x, " attack_x=", _attack_x, " updash=", _updash_enabled)


func _time_to_setter_contact(ball) -> float:
	if _setter == null or not is_instance_valid(_setter):
		return -1.0
	var samples: Array = []
	_traj.simulate(ball.global_position, ball.velocity, _traj.snapshot_forces(ball), {"duration": 1.2, "samples": samples})
	var r: float = maxf(85.0, float(_setter.atk_area.range))
	for s in samples:
		var p := Vector2(float(s[1]), float(s[2]))
		if p.distance_to(_setter.global_position) <= r and p.x * side > 0.0:
			return float(s[0])
	return -1.0


func _do_set(ball) -> void:
	var last_toucher = ball.atker
	if _setter == null or not is_instance_valid(_setter) or _setter == last_toucher or _setter.is_hit:
		_choose_emergency_setter(last_toucher)
	if _attacker == null or not is_instance_valid(_attacker) or _attacker == last_toucher or _attacker.is_hit:
		_choose_attacker(last_toucher)
	if _back_row_rules_on():
		_ensure_back_row_roles(last_toucher)
	if _setter == null:
		return

	var pred := _get_pred(ball)
	var tx: float = NAN
	if not pred.is_empty() and not bool(pred.get("hit_net", false)):
		tx = float(pred.get("landing_x", NAN))
	var px: float = tx if not is_nan(tx) else float(ball.target_position.global_position.x)
	px = _clamp_own(px, 25.0, 860.0)
	var t_left: float = float(pred.get("landing_time", 1.0))

	# 提前起跳 + 二段跳：第一触后球飞向二传时就跳，不等二传触球（原版起跳提前量 ~95f）。
	_try_early_jump(ball, t_left)

	# 原版 second_ball 在 is_reaction_over 前只移动、不触球；BT 同样等 0.6s 反应再二传/二触攻。
	if not _react_ready():
		if _debug and Engine.get_physics_frames() % 12 == 0:
			print("[BT-React] set blocked frame=", Engine.get_physics_frames(), " ready=", _react_ready_frame, " hit=", ball.hit_times)
		_move_to(_setter, px, true)
		if _attacker != null and is_instance_valid(_attacker):
			_move_to(_attacker, _attack_x, false)
		_move_others_home([_setter, _attacker, _receiver])
		return

	# 第二触直接进攻：快攻一传/拦回球后，第二触不再等二传，由网前攻手直接打。
	# 二传自己的二触进攻已在 _do_receive 的 setter_quick 通道里把快攻一传直接送到网前；
	# 这里不再用普通二传位的球硬起跳（会等到落地前才按，且容易失配）。
	# 二传二触进攻（二传自己打二次球/探头）：球进二传拍击区那一帧直接 atk_rpc，
	# 不走起跳/挥臂窗口（二传站位不是第三触攻手的起跳位，走 _do_attack 会一直等到球落地）。
	if _setter_attack_pending and _setter != null and is_instance_valid(_setter) \
			and str(_setter.player_name) == "SecondAtker" and _setter != last_toucher \
			and _can_call_near_net_attack(_setter) \
			and not _setter.is_hit and not _setter.animation_player.is_playing() \
			and _setter.is_in_atk_area and _setter.is_ball_in_area \
			and -float(ball.global_position.y) > 180.0 and -float(ball.global_position.y) < 650.0:
		_setter_attack_pending = false
		_attacker = _setter
		_second_atk_mode = true
		_plan_ready = false
		_plan_dir = Vector2.ZERO
		_compute_attack_plan(_setter, ball)
		if _plan_ready:
			_setter.atk_rpc(0, _plan_dir)
		else:
			_setter.atk_rpc(ATK_NORMAL)
		_second_atk_mode = false
		_attack_done = true
		_we_attacked = true
		if _debug:
			print("[BT-Director] setter second attack f=", Engine.get_physics_frames(), " pos=", _setter.global_position, " ball=", ball.global_position, " plan=", _plan_ready, " style=", _plan_style)
		return
	var sa = _attacker
	if sa == null or not is_instance_valid(sa) or sa == last_toucher \
			or sa.is_hit or sa.animation_player.is_playing():
		sa = _choose_quick_attacker(last_toucher)
	if sa != null and is_instance_valid(sa) and sa != last_toucher:
		var gap_est: float = (Time.get_ticks_msec() / 1000.0 - _first_touch_time) + maxf(t_left, 0.0)
		var want_second: bool = false
		if _first_touch_was_service and not _quick_pass and not _opp_blocked_us:
			want_second = false
		elif _quick_pass:
			want_second = true
		elif _opp_blocked_us and gap_est <= 1.35 and difficulty != "easy" \
				and float(pred.get("max_height", 0.0)) > 430.0 and -float(ball.global_position.y) > 120.0:
			want_second = true
		# 官方21 加“预测最高点>430 才二触攻”把 T2 得分 50→31，已回退；
		# 低平二触攻虽然有失误，但整体收益更高（官方18 的 41 分来自三触/二触攻）。
		if want_second and -float(ball.global_position.y) > 80.0 and float(ball.global_position.y) > -650.0:
			_attacker = sa
			_second_atk_mode = true
			_attack_done = false
			_plan_ready = false
			_plan_attacker = null
			_plan_dir = Vector2.ZERO
			_attack_x = _clamp_own(_quick_x if _quick_pass else _attack_x_for(_attacker), 140.0, 380.0)
			_move_to(_attacker, _attack_x, true)
			_move_others_home([_attacker])
			if _debug:
				print("[BT-Director] second_atk decide gap=", gap_est, " px=", px, " attacker=", _attacker.player_name, " quick=", _quick_pass, " t=", Time.get_ticks_msec())
			return
	_second_atk_mode = false
	# 走正常二传时，攻手不能同时是二传；快速二触攻被取消后要重新选攻手/二传。
	if _attacker == _setter or _attacker == last_toucher or _attacker == null or not is_instance_valid(_attacker):
		_choose_attacker(last_toucher)

	# 若已排出的一传落点离二传太远，及时换更近的队员组织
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
		_move_to(_attacker, _attack_x, false)
	_move_others_home([_setter, _attacker, _receiver])

	# 空摘：二传起跳（必要时空中冲刺再拔高）在更高击球点传球，
	# 对应高质量对局里二传触球点 y 约 -200~-270、二传峰值 450~570。
	if _setter != null and is_instance_valid(_setter):
		var set_above: float = float(_setter.global_position.y) - float(ball.global_position.y)
		if _setter.is_on_floor():
			if absf(float(_setter.global_position.x) - float(ball.global_position.x)) < 260.0 \
					and bool(ball.force_arr.is_empty()) and float(ball.velocity.y) > -40.0 \
					and set_above > 120.0 and set_above < 560.0 and _setter.jump_cd:
				_setter.jump(float(_setter.jump_force) * clampf(set_above / 420.0, 0.45, 1.0))

	if _setter.is_in_atk_area and _setter.is_ball_in_area and not _setter.is_hit and not _setter.is_dig_cd \
			and absf(float(ball.global_position.x) - float(_setter.global_position.x)) <= 60.0 and not _dig_locked(ball):
		_second_touch(ball)


func _second_touch(ball) -> void:
	_attack_done = false
	_last_touch_x = float(_setter.global_position.x)
	var target_x: float = _attack_x
	if _attacker != null and is_instance_valid(_attacker):
		# 让球落到攻手附近，而不是让攻手追着球跑。
		# 官方11/12 尝试“二传落点靠网 55 + 人站落点后 55 + 高弧 740”把触球高提到 512，
		# 但人-球横差仍 63、T1 拦网率 64%，得分 18/8；回退到落点=攻手位（官方8 最佳 18 分）。
		target_x = _clamp_own(_attacker.global_position.x, 80.0, 620.0)
	var _t0: int = Time.get_ticks_usec()
	var res: Dictionary = _traj.solve_custom_dig(
		ball.global_position, ball.velocity, ball.shooter != null,
		float(_setter.final_set_force), team_dir, target_x,
		{"desired_peak": 650.0, "min_peak": 490.0, "max_time": 3.2, "min_x": 60.0, "max_x": 800.0}
	)
	# 二传失败重试：低球/近网就降低弧线（峰值 480、下限 220），仍要求落在攻手位；
	# 实在不行再走安全高球兜底。官方29 的 14 个“二传后无人扣”里有一半来自这里。
	if not bool(res.get("ok", false)):
		var res2: Dictionary = _traj.solve_custom_dig(
			ball.global_position, ball.velocity, ball.shooter != null,
			float(_setter.final_set_force), team_dir, target_x,
			{"desired_peak": 480.0, "min_peak": 220.0, "max_time": 3.6, "min_x": 60.0, "max_x": 800.0}
		)
		if bool(res2.get("ok", false)):
			res = res2
	if bool(res.get("ok", false)):
		var dir: Vector2 = res["dir"]
		var length: float = float(res["length"])
		_setter.dig_rpc(DIG_DEFEND, false, dir, length)
	else:
		# 兜底必须是留在我方半场的高球，绝不能把第二触直接垫过网。
		var fb_dir := Vector2(side * 0.06, -1.0).normalized()
		var fb_len := 0.55
		var fb_ok := false
		if res.has("dir") and res.get("dir") != null:
			var d: Vector2 = res["dir"]
			var l: float = clampf(float(res.get("length", 0.6)), 0.35, 0.85)
			var test_land = res.get("landing_x", NAN)
			if d != Vector2.ZERO and (test_land == null or is_nan(float(test_land)) or float(test_land) * side > 10.0):
				fb_dir = d
				fb_len = l
				fb_ok = true
		if not fb_ok:
			# 用当前球位置直接验证安全高垫是否留本方；不行就退回保守方向。
			pass
		_setter.dig_rpc(DIG_DEFEND, false, fb_dir, fb_len)
		_report_error("second_touch_solver_failed")
		if _debug:
			print("[BT-Director] second touch solver failed setter=", _setter.player_name, " force=", float(_setter.final_set_force), " shooter=", ball.shooter != null, " pos=", ball.global_position, " vel=", ball.velocity, " target=", target_x, " res=", res)
	_attack_x = target_x
	emit_signal("touch_issued", _setter, "set", res)
	if _debug:
		print("[BT-Director] set ", _setter.player_name, " pos=", _setter.global_position, " ball=", ball.global_position, " target=", target_x, " us=", Time.get_ticks_usec() - _t0, " res=", res)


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
	if _back_row_rules_on():
		_ensure_back_row_roles(last_toucher)
		return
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
	var best = _pick_attacker_scored([last_toucher, _setter])
	if best == null:
		for p in opponents:
			if p != null and is_instance_valid(p) and p != last_toucher and not p.is_hit and p != _setter \
					and _can_call_near_net_attack(p):
				best = p
				break
	_attacker = best


func _attacker_role_weight(p) -> float:
	# 副攻/主攻都作为第三触攻手（回放 Main 42% / Sub 47%）；二传只作奇兵。
	var name := str(p.player_name)
	if name == "SubAtker":
		return 0.25 if _main_attack_mode else 0.30
	if name == "MainAtker":
		return 0.25 if _main_attack_mode else 0.16
	return -0.25


func _pick_attacker_scored(exclude: Array):
	var best = null
	var best_score := -INF
	for p in opponents:
		if p == null or not is_instance_valid(p) or p.is_hit:
			continue
		if p.animation_player.is_playing():
			continue
		if p in exclude:
			continue
		if not _can_call_near_net_attack(p):
			continue
		var t: float = absf(p.global_position.x - _attack_x) / maxf(float(p.move_speed), 1.0)
		var score: float = _attacker_role_weight(p) - t * 0.55 + randf() * 0.18
		if p == _receiver:
			score -= 0.12
		if score > best_score:
			best_score = score
			best = p
	return best


func _choose_quick_attacker(last_toucher):
	# 快攻/拦回球第二触：优先选离网前最近的可用攻手，副攻略优先但不固定。
	var best = null
	var best_score := -INF
	for p in opponents:
		if p == null or not is_instance_valid(p) or p == last_toucher or p.is_hit:
			continue
		if p.animation_player.is_playing():
			continue
		if not _can_call_near_net_attack(p):
			continue
		var t: float = absf(p.global_position.x - _quick_x) / maxf(float(p.move_speed), 1.0)
		var score: float = _attacker_role_weight(p) - t * 0.8 - absf(p.global_position.x) * 0.001
		if score > best_score:
			best_score = score
			best = p
	return best


func _choose_attacker_avoiding(exclude: Array) -> void:
	_attacker = _pick_attacker_scored(exclude)


## 预测球下落到目标高度（如 -480）时的 x；若球峰值达不到该高度，取峰值处 x。
## 攻手站到该 x，球会在身体上方 ~100px 处经过，正好落在挥臂命中圈里。
func _contact_x_for(ball, target_h: float = 480.0) -> float:
	var samples: Array = []
	_traj.simulate(ball.global_position, ball.velocity, _traj.snapshot_forces(ball), {"duration": 3.2, "samples": samples})
	if samples.is_empty():
		return float(ball.global_position.x)
	var peak_idx := 0
	var peak_h := -INF
	for i in range(samples.size()):
		var h: float = -float(samples[i][2])
		if h > peak_h:
			peak_h = h
			peak_idx = i
	if peak_h >= target_h:
		for i in range(peak_idx, samples.size()):
			if -float(samples[i][2]) <= target_h and float(samples[i][4]) > 0.0:
				return float(samples[i][1])
	return float(samples[peak_idx][1])


func _do_attack(ball) -> void:
	if _attack_done:
		return
	var last_toucher = ball.atker
	if _debug and _second_atk_mode:
		print("[BT-Director] attack2nd enter attacker=", (_attacker.player_name if _attacker != null and is_instance_valid(_attacker) else "null"), " setter=", (_setter.player_name if _setter != null and is_instance_valid(_setter) else "null"), " last=", (last_toucher.player_name if last_toucher != null else "null"), " hit=", ball.hit_times, " bt=", _our_touches(ball), " hitflag=", (_attacker.is_hit if _attacker != null and is_instance_valid(_attacker) else true), " anim=", (_attacker.animation_player.is_playing() if _attacker != null and is_instance_valid(_attacker) else true))
	var setter_self_attack: bool = _second_atk_mode and _attacker != null and is_instance_valid(_attacker) and _attacker == _setter
	if not setter_self_attack and (_attacker == null or not is_instance_valid(_attacker) or _attacker == last_toucher \
			or not _can_call_near_net_attack(_attacker) \
			or (_attacker == _setter and _ft_attack_mode == "" and not _second_atk_mode) \
			or _attacker.is_hit or _attacker.animation_player.is_playing()):
		if _second_atk_mode:
			_attacker = _choose_quick_attacker(last_toucher)
		if _attacker == null or not is_instance_valid(_attacker) or _attacker == last_toucher or _attacker.is_hit \
				or _attacker.animation_player.is_playing():
			_choose_attacker(last_toucher)
	if _attacker == null:
		return
	if not _can_call_near_net_attack(_attacker):
		_attacker = null
		return
	var attacker = _attacker

	var pred := _get_pred(ball)
	var tx: float = NAN
	if not pred.is_empty() and not bool(pred.get("hit_net", false)):
		tx = float(pred.get("landing_x", NAN))
	if is_nan(tx):
		tx = float(ball.target_position.global_position.x)
	var px: float = _clamp_own(tx, 30.0, 860.0)

	# 实测：站到落点正下方（触球点 -410~-430）比往前挪 70px 的高触点（-530）
	# 更不容易被炼狱的网口拦网手拦死；v24 往前挪后拦网率反而从 31% 升到 56%。
	# 官方24 同配置复测得 28 分（官方18 为 50），批次方差大；再测一次“深位二传插值”
	# （官方23 得 43），比较均值后再定最终版。
	var stand_x: float = px
	var is_quick_atk: bool = _second_atk_mode or _quick_pass or _ft_attack_mode != ""
	if _blend_override >= 0.0 and last_toucher != null and is_instance_valid(last_toucher) \
			and last_toucher.team == team and _last_touch_x != 0.0:
		stand_x = _clamp_own(lerpf(px, _last_touch_x, _blend_override), 60.0, 860.0)
	elif is_quick_atk and _ft_attack_mode == "":
		# 二触快攻：球从第一触者斜飞到近网攻手点，触球点更靠近第一触者；深位一传用 0.45 插值。
		# 官方35 用这套（深位 0.45/浅位站落点）打出 T2 二触 308 次、仅 12 次一触后断链。
		if last_toucher != null and is_instance_valid(last_toucher) and last_toucher.team == team \
				and absf(_last_touch_x) > 430.0:
			stand_x = _clamp_own(lerpf(px, _last_touch_x, 0.45), 60.0, 860.0)
		else:
			stand_x = px
	else:
		stand_x = _clamp_own(_contact_x_for(ball, 480.0), 60.0, 860.0)
	if _debug and Engine.get_physics_frames() % 15 == 0:
		print("[BT-Director] atk geom pos=", attacker.global_position, " ball=", ball.global_position, " px=", px, " stand=", stand_x, " lt=", (last_toucher.player_name if last_toucher != null else "null"), " ltx=", _last_touch_x, " second=", _second_atk_mode, " blend=", _blend_override)
	# 地面助跑到“上一触者→落点”55% 的触球点（stand_x）；起跳后（下面）再追球当前 x。
	# 试过 T1 的 move_ball(200) 贴球后方：对三触正常，但快攻时球从深位飞向网前，
	# 攻手反被带向底线、永远追不上（official36 一触后断链 47 次）；已回退。
	_move_to(attacker, stand_x, false)
	# 训练与对抗统一：攻球出手前就把保护者放到 |x|≈120（回放 own_cover 保护点 120），
	# 并在攻手起跳时提前起跳。
	_post_attack_cover([attacker])

	var ball_above: float = attacker.global_position.y - ball.global_position.y
	var low_peak: bool = float(pred.get("max_height", 0.0)) < 430.0

	# 回放：Main/Second 在二传触球后约 61f 起跳（起跳→触球 77/88f）；Sub 在 _do_set 里
	# 已提前跳（二传前 ~26f）。这里只补 Main/Second 的“二传后 61f 跳 + 二段跳”。
	if _early_after_enabled and not _early_jump_done and _setter_touch_frame >= 0 \
			and str(attacker.player_name) in ["MainAtker", "SecondAtker"] \
			and Engine.get_physics_frames() >= _setter_touch_frame + 10 \
			and attacker.is_on_floor() and attacker.jump_cd and not attacker.is_hit \
			and absf(float(attacker.global_position.x) - stand_x) < 180.0:
		attacker.jump(float(attacker.jump_force))
		_early_jump_done = true
		_early_jump_x = float(attacker.global_position.x)
		if _updash_enabled and attacker.can_dash:
			attacker.dash(Vector2(0.0, -1.0))
		_cover_jump(attacker)
		if _debug:
			print("[BT-Director] early jump(after set) f=", Engine.get_physics_frames(), " att=", attacker.player_name, " set_f=", _setter_touch_frame, " x=", attacker.global_position.x, " stand=", stand_x, " updash=", _updash_enabled)

	if attacker.is_on_floor():
		# 球还在上升时就起跳（不再等 force 结束/球停止上升），否则起跳太晚，
		# 触球点会落在 -340~-400 的低位，正好撞上对方网口拦网手。
		# 先跑到触球点再起跳（35px 内），起跳时横向速度已降下来；原来 100px 就跳，
		# 会带着 500+ 横向速度冲过球（快攻/二传后挥空的主因）。
		var jump_near: float = 100.0 if (is_quick_atk or _jump_above_limit > 0.0) else 45.0
		var jump_above_lim: float = _jump_above_limit if _jump_above_limit > 0.0 else float(attacker.jump_force) / 1800.0
		var wait_early_ms := _early_after_enabled and _setter_touch_frame >= 0 \
				and str(attacker.player_name) in ["MainAtker", "SecondAtker"] \
				and Engine.get_physics_frames() < _setter_touch_frame + 10
		# 普通三触等高球：等球升到接近击球点再跳（球还在低位上升就跳会弱跳/落地/二次跳，
		# 最后在低触点挥臂 = “扣球对不上点”）；二触快攻/探头/补扣才允许早跳。
		var min_jump_above: float = 35.0 if _ft_attack_mode != "" else (120.0 if is_quick_atk else 330.0)
		if not wait_early_ms and absf(attacker.global_position.x - stand_x) < jump_near \
				and ball_above > min_jump_above and ball_above < jump_above_lim \
				and not attacker.is_hit:
			var factor: float = clampf(ball_above / (attacker.jump_force / 10000.0), 0.55, 1.0)
			attacker.jump(attacker.jump_force * factor)
			_cover_jump(attacker)
			if _debug:
				print("[BT-Director] jump f=", Engine.get_physics_frames(), " pos=", attacker.global_position, " ball=", ball.global_position, " above=", ball_above, " factor=", factor, " can_dash=", attacker.can_dash, " vx=", attacker.velocity.x)
	else:
		# 起跳后留在触球点附近等球过顶；二触快攻/低弧球横向跟球。
		# 注意：这里不再用空中上冲（up_dash）——把 can_dash 留给扣球前一刻的
		# “冲刺扣”（dash_team 提高 velocity.x → final_spike_force）。
		if _early_jump_done:
			# 提前跳后攻手在空中，靠横向移动追球当前 x（提前跳到 stand_x 会在球到拍击点时差 40–55px）。
			_move_to(attacker, _clamp_own(float(ball.global_position.x), 60.0, 860.0), false)
		elif is_quick_atk or low_peak:
			_move_to(attacker, _clamp_own(float(ball.global_position.x), 60.0, 860.0), false)
		else:
			_move_to(attacker, stand_x, false)
		# 空中上冲（二段跳）够更高击球点；球在身下时才下冲追球。
		if attacker.can_dash and not attacker.is_hit:
			# 默认用 up_dash 保触球高度（官方50 3-0 的配置）；扣球前一刻的
			# dash_team 只在 can_dash 仍可用时触发（预留给后续 A/B，不牺牲高度）。
			if _updash_enabled and not _early_jump_done and ball_above > 0.0:
				attacker.dash(Vector2(0.0, -1.0))
				if _debug:
					print("[BT-Director] updash pos=", attacker.global_position, " ball=", ball.global_position, " above=", ball_above)
			elif ball_above < -55.0:
				attacker.dash(Vector2(0.0, 1.0))

	# 扣球方案提前算好（球还在上升/刚过高点时），出手帧只发指令，
	# 不在可扣到的瞬间跑耗时解算，避免手机卡顿导致挥空。
	# 必须等球到高点/开始下落再挥臂：v5 在球上升段就按（球还在往上跑），挥臂追不上，
	# 出现“指令发了但没碰到球、球直接落地”的空挥。can_spike 只是“球在检查圈内”，
	# 检查圈比挥臂命中圈大；在圈边就按会挥空、球直接落下（训练/对抗里的“二传后无人扣”）。
	# 等球到人身前 ~55px 且高于身体再按（对比成功样本：hit3 dx 中位 43、球在身体上方 103px）。
	var press_dx: float = absf(float(ball.global_position.x) - float(attacker.global_position.x))
	var press_above: float = float(attacker.global_position.y) - float(ball.global_position.y)
	var setter_dump: bool = _second_atk_mode and attacker == _setter
	var min_press_h: float = 90.0 if _ft_attack_mode != "" else (float(Game.web_height) + 110.0 if is_quick_atk else float(Game.web_height) + 30.0)
	var press_ok: bool = not attacker.animation_player.is_playing() and not attacker.is_hit \
		and attacker.can_spike and float(attacker.ball_dis) <= 245.0 \
		and -float(ball.global_position.y) > min_press_h \
		and float(ball.velocity.y) > -160.0 and _react_ready()
	if setter_dump:
		# 二传自己二触进攻用更宽松的窗口：二传的起跳/站位本来不是按第三触攻手的节奏排的，
		# 严格窗口会一直等到落地前才按甚至按不出（之前 Second 二触进攻 0 次）；只要球在
		# 检查圈内、离身体够近就按，方向由 _compute_attack_plan 选。
		press_ok = not attacker.animation_player.is_playing() and not attacker.is_hit \
			and attacker.can_spike and float(attacker.ball_dis) <= 245.0 \
			and -float(ball.global_position.y) > 260.0 \
			and press_dx <= 55.0 and press_above >= 40.0 and press_above <= 130.0 and _react_ready()
	elif not is_quick_atk:
		# 三触高球：等球到人身前且高于身体 30~120px 再按，避免在检查圈边缘挥空。
		# 提前起跳 + 二段跳后，人的最高点可以贴到球的高度（press_above≈0）；此时不能再要求
		# 球高于身体 30px，否则永远不按（early-jump 挥空的主因）。允许 -20..115。
		# 低平球（low_peak）也不再跳过窗口：跳过会让球在身体上方 160px 时就按，看起来“对不上点”。
		var min_above: float = -20.0 if _early_jump_done else 30.0
		press_ok = press_ok and press_dx <= 55.0 and press_above >= min_above and press_above <= 110.0
	elif _ft_attack_mode == "":
		# 二触快攻：二传/攻手起跳后球在身体上方 40–170px、水平差 ≤55px 再按；
		# 之前上限 120 会把二传二触压到落地前 254px 的低点才按（看起来对不上点）。
		press_ok = press_ok and press_dx <= 60.0 and press_above >= 40.0 and press_above <= 220.0
	if press_ok:
		# 冲刺扣（正确语义）：扣球前一刻朝对方半场冲刺（原版 AI_atk 的 dash_team），
		# 提升 velocity.x → final_spike_force 里的 (team_dir*vx/1200) 项，出球更快；
		# 不是助跑阶段的地面冲刺（助跑冲刺会提前耗掉 can_dash）。
		if attacker.can_dash and not attacker.is_hit:
			attacker.dash(Vector2(team_dir, 0.0))
			if _debug:
				print("[BT-Director] spike dash pos=", attacker.global_position, " ball=", ball.global_position, " vx=", attacker.velocity.x)
		# 在可扣到的这一帧用当前球状态现算（原来提前 0.2~0.4s 预演，球已经下坠了
		# 100~200px，落点/过网点全算偏，所以经常下网或砸在拦网手上）。
		_plan_ready = false
		_plan_dir = Vector2.ZERO
		_compute_attack_plan(attacker, ball)
		if _plan_ready:
			if _debug:
				print("[BT-Director] attack CUSTOM f=", Engine.get_physics_frames(), " att=", attacker.player_name, " can_dash=", attacker.can_dash, " plan=", _plan_dir, " style=", _plan_style, " target=", _plan_target, " net_y=", _plan_net_y, " pos=", attacker.global_position, " ball=", ball.global_position)
			attacker.atk_rpc(0, _plan_dir)
		else:
			if _debug:
				print("[BT-Director] attack fallback NORMAL pos=", attacker.global_position, " ball=", ball.global_position)
			attacker.atk_rpc(ATK_NORMAL)
		# 一次扣球只消费一次方案；下一轮即使还是同一个二传/攻手也要重新预演。
		_plan_ready = false
		_plan_dir = Vector2.ZERO
		_attack_done = true
		_we_attacked = true
		_second_atk_mode = false
	elif _debug and Engine.get_physics_frames() % 12 == 0:
		print("[BT-Director] attack wait pos=", attacker.global_position, " ball=", ball.global_position, " above=", ball_above, " floor=", attacker.is_on_floor(), " can_spike=", attacker.can_spike, " dis=", attacker.ball_dis, " anim=", attacker.animation_player.is_playing(), " plan=", _plan_ready, " stand=", stand_x)


func _compute_attack_plan(attacker, ball) -> void:
	var _t0: int = Time.get_ticks_usec()
	# ---- 对抗模式：按对方拦网/防守站位与触点高度，多目标多风格评估 ----
	var opps := _opponents()
	var blockers := _opponent_blockers(ball)
	var contact_est: float = -float(ball.global_position.y)
	# 注意 contact_est 是球高（-ball.y）：高球是 >=450，不是 <=360（旧代码写反，导致 kill 只在低球出现）。
	var high_contact: bool = contact_est >= 450.0
	# 候选池：近网/中区/深区 + 对方防守人之间空档。先按几何粗排，最多算 2 个目标，
	# 避免一次扣球跑 7×3×9 次预演（实测 80ms+，手机上会卡）。
	var pool: Array = []
	for depth in [160.0, 230.0, 320.0, 430.0, 560.0, 680.0, 780.0, 820.0]:
		pool.append(-side * depth)
	var sorted_x: Array = []
	for o in opps:
		sorted_x.append(o.global_position.x)
	sorted_x.sort()
	for i in range(sorted_x.size()):
		var ox: float = float(sorted_x[i])
		if ox * team_dir > 40.0:
			for d in [-150.0, 150.0]:
				pool.append(clampf(ox + d, 70.0, 860.0) * (-side))
	var uniq: Array = []
	for t in pool:
		var tt: float = clampf(absf(float(t)), 80.0, 825.0)
		var sx: float = -side * tt
		var dup := false
		for u in uniq:
			if absf(float(u) - sx) < 35.0:
				dup = true
				break
		if not dup:
			uniq.append(sx)
	# 先看拦网：有拦网手时优先贴网低平（从手臂下穿）或高过顶；无拦网时优先空档。
	var ranked: Array = []
	for t in uniq:
		var gap0: float = 9999.0
		for o in opps:
			gap0 = minf(gap0, absf(float(t) - float(o.global_position.x)))
		var ad0: float = absf(float(t))
		var sc0: float = minf(gap0, 260.0) / 260.0 * 1.8 + (0.35 if ad0 > 450.0 else 0.2)
		if not blockers.is_empty():
			# 复盘数据：2 人拦网时 deep 扣死 28.0%/胜 78.2%，near 5.2%/50.9%；
			# 所以拦网下仍优先深区/空档，只有低触点+近网才把 near 当候选。
			if ad0 > 500.0:
				sc0 += 0.6
			elif ad0 < 330.0 and contact_est <= 320.0:
				sc0 += 0.5
		ranked.append([sc0, float(t)])
	ranked.sort_custom(func(a, b): return float(a[0]) > float(b[0]))
	var uniq2: Array = []
	for item in ranked:
		uniq2.append(float(item[1]))
		if uniq2.size() >= 2:
			break
	# 炼狱数据：T2 三触 51% 被拦（T1 拦网手在 -260 左右）。低触点三触即使落点
	# 离防守人远也先被拦死；把“最深角 820/760”放前面，让球过网时尽量高（≈-360），
	# 先过拦网手再谈防守人。是否有效以官方局验证。
	if not blockers.is_empty() and contact_est < 450.0 and not _second_atk_mode and _ft_attack_mode == "":
		uniq2 = [-side * 820.0, -side * 760.0]
	# 高球（尤其副攻高触点）加入近网 kill 候选：副攻不能只会打深区平扣。
	# 回放：2 人拦网时 Kill near 被拦 54.6%、deep 扣死 28.0%/被拦 32.2%；
	# 所以 2 人拦网默认 deep/flat，近网 Kill 候选只在 0–1 人拦网时加入。
	if high_contact and blockers.size() <= 1 and not _second_atk_mode:
		for nt in [-side * 200.0, -side * 320.0]:
			var has_near := false
			for u in uniq2:
				if absf(float(u) - float(nt)) < 35.0:
					has_near = true
					break
			if not has_near:
				uniq2.append(nt)
	var best_sol := {}
	var best_score := -INF
	var best_style := "flat"
	var best_target := 0.0
	var best_net_y := 0.0
	for target in uniq2:
		var styles: Array = ["flat"]
		# 高触点、近网时再试一次 kill（更陡、更短），只多 1 次解算。
		if high_contact and absf(float(target)) <= 330.0 \
				and (blockers.size() <= 1 or (contact_est >= 500.0 and absf(float(target)) <= 220.0)):
			styles.append("kill")
		for style in styles:
			var sol: Dictionary = _traj.solve_spike(attacker, ball, float(target), style, _attack_opts(style))
			if not bool(sol.get("ok", false)):
				continue
			if bool(sol.get("hit_net", false)):
				continue
			var lx = sol.get("landing_x", NAN)
			if lx == null or is_nan(float(lx)):
				continue
			if float(lx) * team_dir < 30.0 or absf(float(lx)) > 885.0:
				continue
			var net_info := _net_cross_info(sol, ball)
			var net_y: float = float(net_info[0])
			var t_net: float = float(net_info[1])
			var risk := 0.0
			for b in blockers:
				if absf(float(b.global_position.x)) > 115.0:
					continue
				var by: float = float(b.global_position.y)
				if b.is_on_floor():
					by = -300.0
				else:
					by = by + float(b.velocity.y) * t_net + 500.0 * t_net * t_net
				if absf(net_y - by) < 102.0:
					risk += 1.0
			var gap: float = 9999.0
			for o in opps:
				gap = minf(gap, absf(float(lx) - float(o.global_position.x)))
			var score: float = 0.0
			score += minf(gap, 260.0) / 260.0 * 1.8
			var ad: float = absf(float(lx))
			if ad < 260.0:
				score += 0.18
			elif ad < 450.0:
				score += 0.28
			else:
				score += 0.38
			score += clampf(float(sol.get("landing_speed", 0.0)) / 4500.0, 0.0, 1.2) * 0.7
			if style == "kill":
				score += 0.35
			# 有拦网手时：贴网低平（从手臂下穿过）或高过顶都给一点奖励。
			if not blockers.is_empty():
				if net_y > -250.0:
					score += 0.35
				elif net_y < -430.0:
					score += 0.30
			# 拦网风险只做温和惩罚：对手是“看到球才起跳”，且被拦后还有 25% 补扣/保护；
			# 用 -1000 会把所有深区球否掉，逼出弱近网球，反而被自由人防起。
			score -= risk * 1.2
			if score > best_score:
				best_score = score
				best_sol = sol
				best_style = str(style)
				best_target = float(lx)
				best_net_y = net_y
	if best_sol.is_empty():
		if _debug:
			print("[BT-Director] attack plan failed: no candidate pos=", attacker.global_position, " ball=", ball.global_position, " blockers=", blockers.size(), " us=", Time.get_ticks_usec() - _t0)
		return
	_plan_dir = Vector2(best_sol["dir"])
	_plan_style = best_style
	_plan_target = best_target
	_plan_net_y = best_net_y
	_plan_ready = true
	if _debug:
		var opp_xs: Array = []
		for o in opps:
			opp_xs.append(int(o.global_position.x))
		print("[BT-Director] attack plan style=", best_style, " target=", best_target, " net_y=", best_net_y, " score=", best_score, " spd=", int(float(best_sol.get("landing_speed", 0.0))), " blockers=", blockers.size(), " contact_est=", contact_est, " oppx=", opp_xs, " dir=", _plan_dir, " us=", Time.get_ticks_usec() - _t0)


func _compute_attack_plan_training(attacker, ball, _t0: int) -> void:
	var blocking: bool = _trainee_blocking(ball)
	var trainee_x: float = float(trainee.global_position.x)
	var desired: float = _desired_target_x(trainee_x)
	var targets: Array = []
	if blocking:
		desired = _clamp_player_side(desired - side * 150.0, 70.0, 780.0)
		targets.append(desired)
		targets.append(_clamp_player_side(desired - side * 120.0, 70.0, 820.0))
	else:
		targets.append(desired)
		var near_you: float = _clamp_player_side(trainee_x + side * 40.0, 70.0, 860.0)
		if absf(near_you - desired) > 30.0:
			targets.append(near_you)
	# 副攻高球：优先尝试钉地板（kill），目标放在 trainee 附近，仍要求能弹到（parry window）。
	if not blocking and str(attacker.player_name) == "SubAtker" and -float(ball.global_position.y) >= 450.0:
		var kill_t: float = _clamp_player_side(trainee_x + side * 40.0, 140.0, 420.0)
		var kill_sol0: Dictionary = _traj.solve_spike(attacker, ball, kill_t, "kill", _attack_opts("kill"))
		if bool(kill_sol0.get("ok", false)) and _custom_spike_valid(attacker, ball, kill_sol0, trainee_x, blocking):
			_plan_dir = Vector2(kill_sol0["dir"])
			_plan_target = float(kill_sol0.get("landing_x", kill_t))
			_plan_style = "kill"
			_plan_ready = true
			if _debug:
				print("[BT-Director] attack plan target=", kill_t, " style=kill(dir_sub) dir=", _plan_dir, " pos=", attacker.global_position, " ball=", ball.global_position)
			return
	for target in targets:
		var flat_sol: Dictionary = _traj.solve_spike(attacker, ball, float(target), "flat", _attack_opts("flat"))
		var sol_ok := bool(flat_sol.get("ok", false)) and _custom_spike_valid(attacker, ball, flat_sol, trainee_x, blocking)
		if not sol_ok:
			# 低触点/近网时也试一次 kill 角度；只要还能被弹反就允许。
			var kill_sol: Dictionary = _traj.solve_spike(attacker, ball, float(target), "kill", _attack_opts("kill"))
			if bool(kill_sol.get("ok", false)) and _custom_spike_valid(attacker, ball, kill_sol, trainee_x, blocking):
				flat_sol = kill_sol
				sol_ok = true
				_plan_style = "kill"
			else:
				_plan_style = "flat"
		if sol_ok:
			_plan_dir = Vector2(flat_sol["dir"])
			_plan_target = float(flat_sol.get("landing_x", target))
			_plan_ready = true
			if _debug:
				print("[BT-Director] attack plan target=", target, " style=", _plan_style, " dir=", _plan_dir, " blocking=", blocking, " pos=", attacker.global_position, " ball=", ball.global_position, " us=", Time.get_ticks_usec() - _t0)
			return


func _net_cross_info(sol: Dictionary, ball) -> Array:
	var samples: Array = sol.get("samples", [])
	var prev_x: float = float(ball.global_position.x)
	var prev_y: float = float(ball.global_position.y)
	for s in samples:
		var x: float = float(s[1])
		var y: float = float(s[2])
		if prev_x * team_dir < 0.0 and x * team_dir >= 0.0:
			var dx: float = x - prev_x
			var frac: float = 0.0 if absf(dx) < 0.001 else clampf((0.0 - prev_x) / dx, 0.0, 1.0)
			return [lerpf(prev_y, y, frac), float(s[0])]
		prev_x = x
		prev_y = y
	var fallback_y: float = -20.0
	return [fallback_y, float(sol.get("time_best", 1.0))]


func _opponent_blockers(ball) -> Array:
	var arr: Array = []
	for p in _opponents():
		if not is_instance_valid(p):
			continue
		# 0.73：is_block = can_block_by_rule() && is_block_pose；后排举手只是犯规，不算有效拦网手。
		if not bool(p.is_block):
			continue
		if absf(float(p.global_position.x)) > 300.0:
			continue
		if not p.is_defend:
			continue
		if p.is_on_floor() and not p.is_block:
			continue
		arr.append(p)
	return arr


func _attack_opts(style: String) -> Dictionary:
	var opts := {"duration": 2.4}
	if style == "flat":
		opts["prefer_speed"] = 4700.0
		opts["time_weight"] = 0.4
		opts["want_angle"] = -20.0
	else:
		opts["duration"] = 2.0
		opts["prefer_speed"] = 4800.0
		opts["time_weight"] = 0.4
		opts["want_angle"] = -56.0
	# 训练与对抗统一：满力角度搜索，把出球速度拉到 4500~6000，压缩防守人移动时间。
	opts["full_power"] = true
	opts["max_err_full"] = 100.0 if style == "flat" else 75.0
	return opts


func _custom_spike_valid(attacker, ball, sol: Dictionary, trainee_x: float, blocking: bool = false) -> bool:
	if not bool(sol.get("ok", false)):
		return false
	if _trainee_zone_forbidden():
		return false
	var need_speed: float = _native_parry_min_speed() + 50.0
	if blocking:
		# 玩家正在拦网时，不要求球飞到他当前位置附近（他在网前跳着），
		# 只要过网、落在对方界内、球速仍够弹反练习即可。
		var lx = sol.get("landing_x", NAN)
		if lx == null or is_nan(float(lx)):
			return false
		if bool(sol.get("hit_net", false)):
			return false
		if float(lx) * team_dir < 30.0 or absf(float(lx)) > 885.0:
			return false
		return float(sol.get("landing_speed", 0.0)) >= need_speed
	var samples: Array = sol.get("samples", [])
	var res: Dictionary = sol.get("res", {})
	if res.is_empty() or samples.is_empty():
		return false
	var reach: float = float(trainee.base_atk_range) + 19.9
	return bool(_traj.parry_window_ok(res, samples, trainee_x, reach, team_dir, need_speed))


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
				if roll < 0.95:
					return deep
				return near
			else:
				if roll < 0.25:
					return chase
				if roll < 0.5:
					return mid
				if roll < 0.95:
					return deep
				return near


func _trainee_blocking(ball) -> bool:
	if trainee == null or not is_instance_valid(trainee):
		return false
	if not trainee.is_defend:
		return false
	# 0.73：is_block 已由 can_block_by_rule() 门控（后排恒 false）并包含 is_block_pose；只看有效拦网。
	if not bool(trainee.is_block):
		return false
	if absf(trainee.global_position.x) > 280.0:
		return false
	if trainee.is_on_floor():
		return false
	return true


func _report_error(message: String) -> void:
	var now: int = Time.get_ticks_msec()
	if now - _last_error_log_ms < 800:
		return
	_last_error_log_ms = now
	if _debug:
		print("[BT-Director] ", message)
	emit_signal("director_error", message)
