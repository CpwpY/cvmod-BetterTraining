extends RefCounted
## BetterTraining 的球路预测与传球/扣球解算。
## 物理参数按 0.70 实际场景：球 weight=1000（base_map 覆盖）、resistance=1、
## 重力加速度 1000、物理步长 1/60；球缩放 0.1 后碰撞半径约 19.64。
## 只做预测，不改动游戏里的任何对象。

const DT := 1.0 / 60.0
const GRAVITY := 1000.0
const BALL_WEIGHT := 1000.0
const RESISTANCE := 1.0
const BALL_RADIUS := 19.643
const BALL_AREA_RADIUS := 19.9003
const GROUND_Y := -19.643
## 球心在网面高度低于这个值（更负）才能从网上方通过；否则算撞网。
const NET_CLEAR_Y := -173.6


static func _perp_dir(pos: Vector2, vel: Vector2) -> Vector2:
	var angle_with_down: float = absf(vel.angle_to(Vector2(0, 1)))
	if angle_with_down < deg_to_rad(30.0):
		return Vector2.ZERO
	var dir := Vector2(-vel.y, vel.x)
	if dir.dot(-pos) < 0.0:
		dir = -dir
	return dir


static func snapshot_forces(ball) -> Array:
	var out: Array = []
	if ball == null:
		return out
	for f in ball.force_arr:
		var duration: float = float(f.time)
		if duration <= 0.0:
			continue
		var left: float = float(f.time_left)
		var elapsed: float = duration - left
		if elapsed >= duration:
			continue
		var is_perp: bool = f.has_method("get_normal_toward_origin")
		out.append({
			"kind": "perp" if is_perp else "base",
			"dir": Vector2.ZERO if is_perp else Vector2(f.dir),
			"value": float(f.value),
			"elapsed": elapsed,
			"duration": duration,
		})
	return out


static func make_force(kind: String, dir: Vector2, value: float, duration: float) -> Dictionary:
	return {
		"kind": kind,
		"dir": dir.normalized() if dir != Vector2.ZERO else Vector2.ZERO,
		"value": value,
		"elapsed": 0.0,
		"duration": duration,
	}


## 按游戏物理逐步积分。opts 支持：
##   duration（默认 5s）、stop_ground（默认 true）、stop_at_net（默认 true）、
##   probe_point（Vector2，可选）、probe_radius（float）、
##   samples（Array，可选，每帧追加 [t, x, y, vx, vy, speed]）
static func simulate(pos: Vector2, vel: Vector2, forces: Array, opts: Dictionary = {}) -> Dictionary:
	var max_time: float = float(opts.get("duration", 5.0))
	var stop_ground: bool = bool(opts.get("stop_ground", true))
	var stop_at_net: bool = bool(opts.get("stop_at_net", true))
	var probe_point = opts.get("probe_point", null)
	var probe_radius: float = float(opts.get("probe_radius", 0.0))
	var samples = opts.get("samples", null)

	var result := {
		"landing_x": NAN,
		"landing_time": INF,
		"landing_pos": Vector2(NAN, NAN),
		"landing_speed": 0.0,
		"hit_net": false,
		"net_time": INF,
		"net_y": 0.0,
		"max_height": -pos.y,
		"final_pos": pos,
		"final_vel": vel,
		"closest_dist": INF,
		"closest_speed": 0.0,
		"closest_time": 0.0,
		"closest_pos": pos,
		"steps": 0,
	}
	var cur_forces: Array = []
	for f in forces:
		cur_forces.append(f.duplicate())
	var v := vel
	var p := pos
	var t := 0.0
	var steps := 0
	var max_steps := int(max_time / DT) + 2

	while t < max_time and steps < max_steps:
		# 1) tick force timers (BaseForce.tick)
		var alive: Array = []
		for f in cur_forces:
			f["elapsed"] = float(f["elapsed"]) + DT
			if float(f["elapsed"]) >= float(f["duration"]):
				continue
			alive.append(f)
		cur_forces = alive

		# 2) forces
		var force := Vector2(0.0, BALL_WEIGHT * GRAVITY)
		var speed_now := v.length()
		if speed_now > 0.0001:
			force += -v / speed_now * Vector2(v.x * v.x, v.y * v.y) * RESISTANCE
		for f in cur_forces:
			if str(f["kind"]) == "perp":
				var pdir := _perp_dir(p, v)
				var tp: float = clampf(float(f["elapsed"]) / float(f["duration"]), 0.0, 1.0)
				force += pdir * float(f["value"]) * (1.0 - tp)
			else:
				force += Vector2(f["dir"]) * float(f["value"])
		var acc := force / BALL_WEIGHT

		# 3) velocity_change (x sign clamp)
		var old_vx := v.x
		var new_vx := v.x + acc.x * DT
		if old_vx != 0.0 and new_vx * old_vx <= 0.0:
			new_vx = 0.0
		v.x = new_vx
		v.y += acc.y * DT

		# 4) move
		var prev := p
		p += v * DT
		t += DT
		steps += 1
		result["steps"] = steps
		var height := -p.y
		if height > float(result["max_height"]):
			result["max_height"] = height

		if probe_point != null:
			var d: float = p.distance_to(probe_point)
			if d <= probe_radius or d < float(result["closest_dist"]):
				if d < float(result["closest_dist"]):
					result["closest_dist"] = d
					result["closest_speed"] = v.length()
					result["closest_time"] = t
					result["closest_pos"] = p
		if samples != null:
			samples.append([t, p.x, p.y, v.x, v.y, v.length()])

		# 5) net crossing
		if stop_at_net and ((prev.x > 0.0 and p.x <= 0.0) or (prev.x < 0.0 and p.x >= 0.0)):
			var dx := p.x - prev.x
			var frac: float = 0.0 if absf(dx) < 1e-9 else clampf((0.0 - prev.x) / dx, 0.0, 1.0)
			var y_at_net: float = lerpf(prev.y, p.y, frac)
			if y_at_net > NET_CLEAR_Y:
				result["hit_net"] = true
				result["net_time"] = t - DT + frac * DT
				result["net_y"] = y_at_net
				result["final_pos"] = p
				result["final_vel"] = v
				return result

		# 6) ground
		if stop_ground and p.y >= GROUND_Y:
			var dy := p.y - prev.y
			var frac2: float = 1.0 if absf(dy) < 1e-9 else clampf((GROUND_Y - prev.y) / dy, 0.0, 1.0)
			result["landing_x"] = lerpf(prev.x, p.x, frac2)
			result["landing_time"] = t - DT + frac2 * DT
			result["landing_pos"] = Vector2(result["landing_x"], GROUND_Y)
			result["landing_speed"] = v.length()
			result["final_pos"] = p
			result["final_vel"] = v
			return result

	result["final_pos"] = p
	result["final_vel"] = v
	return result


static func predict_ball(ball) -> Dictionary:
	if ball == null:
		return {}
	return simulate(ball.global_position, ball.velocity, snapshot_forces(ball), {"duration": 3.2})


## 解算自定义传球（Custom Dig）：返回 {ok, dir, length, landing_x, peak, time}。
## target_x 是以球场原点的世界 x；要求落点不越过球网（留在本队半场）。
## opts: desired_peak（默认 220）, min_peak（默认 80）, max_time（默认 2.6）,
##       min_x（默认 30）, max_x（默认 880）
static func solve_custom_dig(ball_pos: Vector2, old_vel: Vector2, shooter_present: bool,
		set_force_value: float, team_dir: float, target_x: float, opts: Dictionary = {}) -> Dictionary:
	var desired_peak: float = float(opts.get("desired_peak", 220.0))
	var min_peak: float = float(opts.get("min_peak", 80.0))
	var max_time: float = float(opts.get("max_time", 2.6))
	var search_time: float = max_time + 0.8
	var min_x: float = float(opts.get("min_x", 30.0))
	var max_x: float = float(opts.get("max_x", 880.0))

	var base_vel := -old_vel / 20.0
	if shooter_present:
		base_vel /= 20.0
	var keep_forces: Array = []
	# 快速解算：按目标距离/目标峰值估一个仰角，再只做长度二分，
	# 避免原来 11 个角度 x 12 次二分的上百次物理预演（手机上会卡）。
	var dir_sign: float = signf(target_x - ball_pos.x)
	if dir_sign == 0.0:
		dir_sign = team_dir
	var dx: float = absf(target_x - ball_pos.x)
	var start_h: float = -ball_pos.y
	var want_rise: float = desired_peak - start_h
	var theta: float = rad_to_deg(atan2(maxf(4.0 * want_rise, 0.18 * maxf(dx, 60.0)), maxf(dx, 60.0)))
	theta = clampf(theta, 28.0, 86.0)
	var angles: Array = [theta]
	if theta < 78.0:
		angles.append(minf(86.0, theta + 12.0))
	else:
		angles.append(maxf(30.0, theta - 12.0))
	var best := {}

	for angle_deg in angles:
		var rad := deg_to_rad(float(angle_deg))
		var dir := Vector2(dir_sign * cos(rad), -sin(rad)).normalized()
		var lo := 0.02
		var hi := 1.0
		var hi_res := _dig_trial(ball_pos, base_vel, keep_forces, dir, hi * set_force_value, search_time)
		var guard := 0
		while guard < 5:
			var hi_lx = hi_res.get("landing_x", NAN)
			if hi_lx != null and not is_nan(float(hi_lx)):
				break
			hi = (lo + hi) * 0.5
			hi_res = _dig_trial(ball_pos, base_vel, keep_forces, dir, hi * set_force_value, search_time)
			guard += 1
		var lo_res := _dig_trial(ball_pos, base_vel, keep_forces, dir, lo * set_force_value, search_time)
		var lx_lo = lo_res.get("landing_x", NAN)
		var lx_hi = hi_res.get("landing_x", NAN)
		if lx_lo == null or is_nan(float(lx_lo)) or lx_hi == null or is_nan(float(lx_hi)):
			continue
		var length_best := lo
		var res_best := lo_res
		var direction_positive: bool = float(lx_hi) >= float(lx_lo)
		for _i in range(6):
			var mid := (lo + hi) * 0.5
			var res := _dig_trial(ball_pos, base_vel, keep_forces, dir, mid * set_force_value, search_time)
			var lx_raw = res.get("landing_x", NAN)
			if lx_raw == null or is_nan(float(lx_raw)):
				hi = mid
				continue
			var lx: float = float(lx_raw)
			var need_more := (lx < target_x) if direction_positive else (lx > target_x)
			if lx == target_x:
				length_best = mid
				res_best = res
				break
			if need_more:
				lo = mid
			else:
				hi = mid
			length_best = mid
			res_best = res
		# 峰值不够时只补 2 个稍大的力度；通常第 1 个就够。
		var try_lengths: Array = [length_best, length_best * 1.12, length_best * 1.28]
		for tl in try_lengths:
			var test_len: float = clampf(float(tl), 0.02, 1.0)
			var test_res: Dictionary = _dig_trial(ball_pos, base_vel, keep_forces, dir, test_len * set_force_value, search_time)
			var lx2 = test_res.get("landing_x", NAN)
			if lx2 == null or is_nan(float(lx2)):
				continue
			if absf(float(lx2) - target_x) > 40.0 or not _reachable(test_res, min_x, max_x):
				continue
			var peak: float = float(test_res["max_height"])
			var t: float = float(test_res["landing_time"])
			if peak < min_peak or t > max_time:
				continue
			var score: float = absf(float(lx2) - target_x) + absf(peak - desired_peak) * 0.3 + t * 3.0
			if best.is_empty() or score < float(best["score"]):
				best = {
					"ok": true,
					"dir": dir,
					"length": test_len,
					"landing_x": float(lx2),
					"peak": peak,
					"time": t,
					"score": score,
				}
		if not best.is_empty():
			break

	if not best.is_empty():
		return best

	# 退路：直接向上偏前打一个高球
	var fallback_dir := Vector2(team_dir * 0.35, -0.95).normalized()
	var fb := _dig_trial(ball_pos, base_vel, keep_forces, fallback_dir, 0.75 * set_force_value, max_time)
	return {
		"ok": false,
		"dir": fallback_dir,
		"length": 0.75,
		"landing_x": float(fb.get("landing_x", NAN)),
		"peak": float(fb.get("max_height", 0.0)),
		"time": float(fb.get("landing_time", max_time)),
		"score": 1e9,
	}


static func _dig_trial(pos: Vector2, base_vel: Vector2, keep_forces: Array, dir: Vector2,
		value: float, max_time: float) -> Dictionary:
	var forces: Array = []
	for f in keep_forces:
		forces.append(f.duplicate())
	forces.append(make_force("base", dir, value, 0.2))
	return simulate(pos, base_vel, forces, {"duration": max_time})


static func _reachable(res: Dictionary, min_x: float, max_x: float) -> bool:
	if bool(res.get("hit_net", false)):
		return false
	var lx = res.get("landing_x", NAN)
	if lx == null or is_nan(float(lx)):
		return false
	return absf(float(lx)) >= min_x and absf(float(lx)) <= max_x


## 预测某位球员用 atk_rpc(type)（自动方向）扣球后的球路。
## 返回 simulate 的结果，外加 ok_net / landing_x 等。
static func predict_spike(player, ball, atk_type: int) -> Dictionary:
	if player == null or ball == null:
		return {}
	var team_dir: float = float(player.team_dir)
	var value: float = float(player.final_spike_force)
	var dir: Vector2 = player.caculate_shooot_dir(atk_type, value)
	if dir == Vector2.ZERO:
		dir = Vector2(team_dir, -1.0)
	var v: Vector2 = ball.velocity * 0.5
	if v.x * team_dir < 0.0:
		v.x /= 10.0
	v.y /= 10.0
	var forces: Array = snapshot_forces(ball)
	var fdir := dir
	if str(player.player_name) == "MainAtker":
		fdir = dir.rotated(deg_to_rad(-team_dir * 15.0))
	forces.append(make_force("base", fdir, value, 0.1))
	if str(player.player_name) == "MainAtker":
		var temp: float = absf(dir.angle_to(Vector2(0, 1)))
		var pv: float = pow(value * 2.5e-05, 1.08) * temp * exp(-float(player.web_dis) * 0.0007)
		if pv > 0.0:
			forces.append(make_force("perp", Vector2.ZERO, pv, 1.5))
	return simulate(ball.global_position, v, forces, {"duration": 4.0})


## 自定义方向扣球（atk_rpc(AtkType.Null, dir_vec)）的球路预测。
## dir_vec 的长度（0~1）决定力度系数（atk_strength = |dir|^2），方向取归一化。
static func predict_spike_custom(player, ball, dir_vec: Vector2, opts: Dictionary = {}) -> Dictionary:
	if player == null or ball == null:
		return {}
	var team_dir: float = float(player.team_dir)
	var length: float = clampf(dir_vec.length(), 0.0, 1.0)
	var dir_n: Vector2 = dir_vec.normalized() if length > 0.0001 else Vector2(team_dir, -1.0).normalized()
	var base_value: float = float(player.final_spike_force)
	var value: float = base_value * length * length
	var v: Vector2 = ball.velocity * 0.5
	if v.x * team_dir < 0.0:
		v.x /= 10.0
	v.y /= 10.0
	var forces: Array = snapshot_forces(ball)
	forces.append(make_force("base", dir_n, value, 0.1))
	if str(player.player_name) == "MainAtker":
		var temp: float = absf(dir_n.angle_to(Vector2(0, 1)))
		var pv: float = pow(value * 2.5e-05, 1.08) * temp * exp(-float(player.web_dis) * 0.0007)
		if pv > 0.0:
			forces.append(make_force("perp", Vector2.ZERO, pv, 1.5))
	var sim_opts := {"duration": 2.8}
	for k in opts.keys():
		sim_opts[k] = opts[k]
	return simulate(ball.global_position, v, forces, sim_opts)


## 解算自定义扣球：在给定题型（flat=平扣 / kill=钉地板）下，
## 反求方向角与力度系数，让球落在 target_x（对手半场内的落点）。
## 返回 {ok, dir, power, angle, landing_x, landing_speed, time, peak, ...}
static func solve_spike(player, ball, target_x: float, style: String = "flat", opts: Dictionary = {}) -> Dictionary:
	if player == null or ball == null:
		return {"ok": false}
	var team_dir: float = float(player.team_dir)
	var angles: Array = []
	if style == "kill":
		angles = [-60.0, -30.0]
	else:
		angles = [-20.0, -4.0, 12.0]
	if opts.has("angles"):
		angles = opts["angles"]
	var duration: float = float(opts.get("duration", 2.4))
	var search_dur: float = duration + 0.25
	var max_err: float = float(opts.get("max_err", 48.0))
	var prefer_speed: float = float(opts.get("prefer_speed", 2500.0))
	var time_weight: float = float(opts.get("time_weight", 4.0))
	var best := {}
	# 满力角度搜索：先找“满力（power=1.0）能落在目标附近”的俯角。
	# 原实现固定 [-20,-4,12] 再二分降力，深区球会被迫降到 0.5~0.7 力度，
	# 出球慢、给防守人 0.35s+ 移动时间；满力 + 更陡俯角才能打出 5000+ 的深区快球。
	if bool(opts.get("full_power", false)):
		var fp_angles: Array = opts.get("power_angles", [-72.0, -62.0, -54.0, -46.0, -39.0, -33.0, -27.0, -21.0, -15.0, -8.0, 0.0, 10.0, 20.0])
		var want_angle0: float = float(opts.get("want_angle", 14.0 if style != "kill" else -56.0))
		var max_err_full: float = float(opts.get("max_err_full", 95.0))
		var want_speed0: float = float(opts.get("prefer_speed", 4000.0))
		var best_fp := {}
		var best_fp_score := INF
		for ang in fp_angles:
			var rad0 := deg_to_rad(float(ang))
			var unit0 := Vector2(team_dir * cos(rad0), -sin(rad0)).normalized()
			var r0: Dictionary = predict_spike_custom(player, ball, unit0, {"duration": search_dur})
			if bool(r0.get("hit_net", false)):
				continue
			var lx0 = r0.get("landing_x", NAN)
			if lx0 == null or is_nan(float(lx0)):
				continue
			if float(lx0) * team_dir < 20.0 or absf(float(lx0)) > 895.0:
				continue
			var err0: float = absf(float(lx0) - target_x)
			if err0 > max_err_full:
				continue
			var t0: float = float(r0.get("landing_time", duration))
			if t0 > duration + 0.12:
				continue
			var spd0: float = float(r0.get("landing_speed", 0.0))
			# 误差优先、其次速度/时间；角度只做轻惩罚，避免为追平角度而牺牲球速。
			var sc0: float = err0 * 1.2 + t0 * time_weight * 0.5 + absf(float(ang) - want_angle0) * 0.25 \
				+ absf(spd0 - want_speed0) * 0.02 + maxf(0.0, 2400.0 - spd0) * 0.8
			if sc0 < best_fp_score:
				best_fp_score = sc0
				best_fp = {"ang": float(ang), "dir": unit0, "lx": float(lx0), "spd": spd0, "t": t0, "score": sc0}
		if not best_fp.is_empty():
			var final_samples: Array = []
			var final_res: Dictionary = predict_spike_custom(player, ball, Vector2(best_fp["dir"]), {"duration": search_dur, "samples": final_samples})
			if not bool(final_res.get("hit_net", false)):
				return {
					"ok": true,
					"dir": Vector2(best_fp["dir"]),
					"power": 1.0,
					"angle": float(best_fp["ang"]),
					"landing_x": float(final_res.get("landing_x", best_fp["lx"])),
					"landing_speed": float(final_res.get("landing_speed", best_fp["spd"])),
					"time": float(final_res.get("landing_time", best_fp["t"])),
					"peak": float(final_res.get("max_height", 0.0)),
					"hit_net": false,
					"score": best_fp_score,
					"res": final_res,
					"samples": final_samples,
				}

	for ang in angles:
		var rad := deg_to_rad(float(ang))
		var unit_dir := Vector2(team_dir * cos(rad), -sin(rad)).normalized()
		var lo := 0.3
		var hi := 1.0
		var res_lo: Dictionary = predict_spike_custom(player, ball, unit_dir * lo, {"duration": search_dur, "stop_at_net": false})
		var res_hi: Dictionary = predict_spike_custom(player, ball, unit_dir * hi, {"duration": search_dur, "stop_at_net": false})
		var lx_lo = res_lo.get("landing_x", NAN)
		var lx_hi = res_hi.get("landing_x", NAN)
		if lx_lo == null or is_nan(float(lx_lo)) or lx_hi == null or is_nan(float(lx_hi)):
			continue
		var far_sign: float = signf(float(lx_hi) - float(lx_lo))
		if far_sign == 0.0:
			far_sign = team_dir
		var power_best: float = hi
		for _i in range(6):
			var mid: float = (lo + hi) * 0.5
			var res_mid: Dictionary = predict_spike_custom(player, ball, unit_dir * mid, {"duration": search_dur, "stop_at_net": false})
			var lx = res_mid.get("landing_x", NAN)
			if lx == null or is_nan(float(lx)):
				hi = mid
				continue
			if (target_x - float(lx)) * far_sign > 0.0:
				lo = mid
			else:
				hi = mid
			power_best = mid
		# 用最终 power 正式预测（含撞网判定）
		var power: float = clampf(power_best, 0.3, 1.0)
		var samples: Array = []
		var res: Dictionary = predict_spike_custom(player, ball, unit_dir * power, {"duration": search_dur, "samples": samples})
		if bool(res.get("hit_net", false)):
			continue
		var lx2 = res.get("landing_x", NAN)
		if lx2 == null or is_nan(float(lx2)):
			continue
		var err: float = absf(float(lx2) - target_x)
		if err > max_err:
			continue
		var peak: float = float(res.get("max_height", 0.0))
		var t: float = float(res.get("landing_time", duration))
		if t > duration + 0.05:
			continue
		var want_angle: float = float(opts.get("want_angle", -56.0 if style == "kill" else 14.0))
		var speed: float = float(res.get("landing_speed", 0.0))
		var score: float = err * 1.5 + absf(float(ang) - want_angle) * 0.8 + t * time_weight \
			+ absf(speed - prefer_speed) * 0.05 + maxf(0.0, 2050.0 - speed) * 1.0
		if best.is_empty() or score < float(best["score"]):
			if OS.get_environment("CV_BT_DEBUG") == "1":
				print("[Traj] spike cand style=", style, " ang=", ang, " power=", power, " lx=", lx2, " spd=", speed, " t=", t, " peak=", peak, " score=", score)
			best = {
				"ok": true,
				"dir": unit_dir * power,
				"power": power,
				"angle": float(ang),
				"landing_x": float(lx2),
				"landing_speed": float(res.get("landing_speed", 0.0)),
				"time": t,
				"peak": peak,
				"hit_net": false,
				"score": score,
				"res": res,
				"samples": samples,
			}
			# 不再找到第一个有效角度就 break：所有角度都参与打分，
			# 这样 want_angle/prefer_speed 才真正生效，球路也不再固定。
	if not best.is_empty():
		return best
	return {"ok": false, "dir": Vector2(team_dir, -0.2).normalized() * 0.8, "power": 0.8, "angle": 0.0,
		"landing_x": NAN, "landing_speed": 0.0, "time": duration, "peak": 0.0, "hit_net": false, "score": 1e9}


## 判断一条扣球轨迹是否满足“玩家可弹反”条件：
## 不撞网、落在玩家半场界内、球在玩家半场时有某一刻速度达到 need_speed 且玩家跑得到。
## need_speed 由调用方按当前游戏原生门槛+余量传入（0.73.2 为 2050；0.73.1 旧门槛 1500+50=1550）。
static func parry_window_ok(res: Dictionary, samples: Array, trainee_x: float, trainee_range: float, team_dir: float, need_speed: float = 2050.0) -> bool:
	if res.is_empty() or bool(res.get("hit_net", false)):
		return false
	var lx = res.get("landing_x", NAN)
	if lx == null or is_nan(float(lx)):
		return false
	# team_dir 属于陪练方：陪练 team2 的 team_dir 为 -1，玩家半场在 x<0
	if float(lx) * team_dir < 30.0 or absf(float(lx)) > 885.0:
		return false
	for s in samples:
		var t: float = float(s[0])
		var x: float = float(s[1])
		var y: float = float(s[2])
		var spd: float = float(s[5])
		if x * team_dir < 5.0:
			continue
		if y > 20.0 or y < -420.0:
			continue
		# 玩家到球的路程：扣除约 0.15s 反应时间后，按玩家移动速度留出容错。
		var reach: float = trainee_range + 680.0 * maxf(0.0, t - 0.15)
		if absf(x - trainee_x) <= reach and spd >= need_speed:
			return true
	return false
