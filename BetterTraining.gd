extends Node
## BetterTraining — 弹反训练（0.70+）
## 通过 ModLoader 的 aux_script 接口加载。
## 在首页训练列表加入「弹反训练」：玩家每回合发球，陪练队真实接发、组织、扣球，
## 玩家练弹反；HUD 实时统计连弹、成功率、反应与失误原因。

const TAG := "[BetterTraining]"
const CONFIG_PATH := "user://BetterTraining.json"
const DIRECTOR_SCRIPT := "TrainingDirector.gd"
const TRAJ_SCRIPT := "Trajectory.gd"

const OWN_ROLE_KEYS := ["MainAtker", "SubAtker", "SecondAtker"]
const OWN_ROLE_LABELS := ["主攻", "副攻", "二传"]
const LINEUP_KEYS := ["standard", "double_main", "double_sub", "all_main"]
const LINEUP_LABELS := ["标准（二传·副攻·主攻）", "双主攻（二传·主攻·主攻）", "双副攻（二传·副攻·副攻）", "全主攻"]
const GOAL_KEYS := ["endless", "combo", "balls", "time"]
const GOAL_LABELS := ["无限连弹", "连弹 N 次", "固定球数（回合）", "固定时长"]
const GOAL_UNITS := ["", "次", "球", "秒"]
const DIFF_KEYS := ["easy", "normal", "hard"]
const DIFF_LABELS := ["入门", "标准", "高压"]
const LINE_KEYS := ["random", "chase", "deep", "mid", "near"]
const LINE_LABELS := ["随机", "追身", "深区（底线）", "中场", "近网"]
const REASON_KEYS := ["early", "late", "far", "miss", "out"]
const REASON_LABELS := {"early": "按早", "late": "按晚", "far": "没到位", "miss": "没按", "out": "打飞/未过网"}

const PARRY_VALUE := 5000000.0
## 0.73 训练设置策略：场地/网高/球大小影响 Trajectory 与站位常量；每回合必须由你发球；3 人队最多 1 名后排。
const TRAIN_BACK_ROW_MAX := 1
const TRAIN_BACK_ROW_SAFE_X := 110.0
const MATCH_PANEL_NOTE := "弹反训练限制：场地/网高/球大小固定 1.0，发球轮转关闭，后排最多 1 人，弹反禁区 0%"

var _booted := false
var _mod_root := ""
var _starting := false
var _session_active := false
var _session_finished := false
var _training_established := false
var _open_settings_after_home := false

# ---------------- 配置 ----------------
var _cfg: Dictionary = {}
var _own_role := "MainAtker"
var _lineup := "standard"
var _difficulty := "normal"
var _goal_type := "balls"
var _goal_value := 10
var _line := "random"
var _hints := true

# ---------------- UI ----------------
var _home_poll_next_ms := 0
var _hud_poll_next_ms := 0

var _settings_layer: CanvasLayer
var _settings_root: Control
var _opt_own: OptionButton
var _opt_lineup: OptionButton
var _opt_goal: OptionButton
var _opt_diff: OptionButton
var _opt_line: OptionButton
var _chk_hints: CheckBox
var _spin_goal: SpinBox
var _goal_unit_label: Label

var _hud_layer: CanvasLayer
var _hud_root: Control
var _hud_panel: PanelContainer
var _lbl_goal: Label
var _lbl_combo: Label
var _lbl_parry: Label
var _lbl_other: Label
var _lbl_reaction: Label
var _lbl_miss: Label
var _lbl_extra: Label
var _lbl_hint: Label
var _btn_pause: Button
var _toast_wrap: CenterContainer
var _toast_label: Label
var _toast_tween: Tween

var _summary_layer: CanvasLayer
var _summary_root: Control

# ---------------- 训练局 ----------------
var _director
var _traj_script: Script
var _trainee = null
var _opponents: Array = []
var _helpers: Array = []
var _near_helper = null
var _deep_helper = null
var _trainee_team = null
var _opp_team = null
var _conns: Array = []
var _saved_game := {}
var _saved_match_overrides: Dictionary = {}
var _settings_guard_busy := false
var _limited_match_panel = null

# ---------------- 统计 ----------------
var _paused := false
var _elapsed := 0.0
var _rounds_completed := 0
var _parries := 0
var _opportunities := 0
var _other_digs := 0
var _protects := 0
var _perfect_blocks := 0
var _misses := 0
var _system_errors := 0
var _serve_errors := 0
var _combo := 0
var _best_combo := 0
var _reaction_total := 0.0
var _reaction_count := 0
var _reasons: Dictionary = {}

# 机会/按键追踪
var _opp_opportunity_active := false
var _opp_start_ms := 0
var _opp_press_count := 0
var _opp_early_press_count := 0
var _opp_press_reason := ""
var _opp_in_range_seen := false
var _opp_other_touch := false
var _opp_perfect_touch := false
var _defend_counted_perfect_frame := -1
var _opp_spike_pending := false
var _opp_spike_player = null
var _waiting_round_reset := false
var _round_ended_captured := false
var _last_parry_ms := -100000
var _prev_swing_playing := false
var _hint_pred_lx := NAN
var _hint_pred_counter := 0
var _helper_pred_lx := NAN
var _helper_pred_frame := -1
var _helper_last_dig_frame := -1
var _helper_last_dig_helper = null
var _helper_perf_usec := 0
var _helper_perf_frames := 0


# ============================ 生命周期 ============================

func apply(mod_root: String) -> void:
	_booted = true
	_mod_root = mod_root
	_load_config()
	_ensure_services()
	set_process(true)
	set_physics_process(true)


func reset() -> void:
	if _session_active or _session_finished or _starting or _training_established:
		_stop_training(false, false)
	_booted = false
	set_process(false)
	set_physics_process(false)
	_close_settings()
	_destroy_hud()
	_close_summary()


func uninstall(_mod_root: String) -> void:
	if FileAccess.file_exists(CONFIG_PATH):
		DirAccess.remove_absolute(CONFIG_PATH)


func _ensure_services() -> void:
	if _traj_script == null:
		_traj_script = load(_mod_root.path_join(TRAJ_SCRIPT))
	if _director == null or not is_instance_valid(_director):
		var dir_script = load(_mod_root.path_join(DIRECTOR_SCRIPT))
		if dir_script != null:
			_director = dir_script.new()
			_director.name = "BetterTrainingDirector"
			add_child(_director)
			_director.director_error.connect(_on_director_error)


func _on_director_error(message: String) -> void:
	if OS.get_environment("CV_BT_DEBUG") == "1":
		print(TAG, " director_error=", message)


# ============================ 主循环 ============================

func _process(_delta: float) -> void:
	if not _booted:
		return
	_suppress_slowmo()
	var now := Time.get_ticks_msec()
	if now >= _home_poll_next_ms:
		_home_poll_next_ms = now + 200
		_ensure_home_button()
		if _open_settings_after_home and not _session_active and not _starting:
			if _find_training_list() != null and is_instance_valid(GameCanvs) and int(GameCanvs.state) == int(GameCanvs.State.HOME):
				_open_settings_after_home = false
				_open_settings()
		if _in_training_settings_context():
			_apply_match_panel_limits()
		else:
			_restore_match_panel_limits()

	if (_session_active or _session_finished) and not _starting and not _training_game_ok():
		_abort_external()

	if _session_active and now >= _hud_poll_next_ms:
		_hud_poll_next_ms = now + 100
		_refresh_hud()


func _physics_process(delta: float) -> void:
	if not _booted or not _session_active or _session_finished or _starting:
		return
	var ball = RoundManager.ball
	if ball == null or _trainee == null or not is_instance_valid(_trainee):
		return
	if Game.is_stop:
		return
	if _paused:
		return
	_suppress_slowmo()
	_elapsed += delta

	# 等待上一回合的新发球就绪
	if _waiting_round_reset:
		if bool(ball.is_service) and bool(ball.disable) and RoundManager.servicer == _trainee:
			_waiting_round_reset = false
			_round_ended_captured = false
			_opp_spike_pending = false
			_opp_opportunity_active = false
			_opp_press_count = 0
			_opp_early_press_count = 0
			_opp_press_reason = ""
			_opp_in_range_seen = false
			_opp_other_touch = false
			_opp_perfect_touch = false
			_prev_swing_playing = false
			if _director != null:
				_director.reset_for_round()
		# 即使还没就绪，也不能操作
		_update_hint(ball)
		return

	if bool(ball.is_falled):
		_update_hint(ball)
		return

	_poll_trainee_swing(ball)
	_update_opportunity(ball)
	if _director != null and _session_active and not _session_finished:
		_director.tick(delta)
	_tick_helpers(ball)
	_update_hint(ball)

	if _goal_type == "time" and _elapsed >= float(_goal_value):
		_finish_session("goal")


func _suppress_slowmo() -> void:
	# 弹反训练里不需要慢动作：AI 传球/弹反触发的 0.3s 慢动作直接拉回 1 倍速。
	if not _session_active or _starting or _paused or _session_finished:
		return
	if Game.is_stop:
		return
	if not is_equal_approx(float(Game.time_scale), 1.0):
		Game.time_scale = 1.0


func _training_game_ok() -> bool:
	if not is_instance_valid(GameCanvs):
		return false
	if not Game.is_game_started:
		return false
	if int(GameCanvs.state) != int(GameCanvs.State.FIGHT):
		return false
	if not is_instance_valid(GameCanvs.fight_control):
		return false
	if not GameCanvs.fight_control.vis_state:
		return false
	return true


func _abort_external() -> void:
	# 玩家从游戏菜单离开训练：不调用 back_title，只收尾
	if _starting:
		return
	_session_active = false
	_session_finished = false
	_training_established = false
	_disconnect_signals()
	if _director != null:
		_director.stop()
	_destroy_hud()
	_close_summary()
	_close_settings()
	_restore_match_panel_limits()
	Game.is_stop = false
	_restore_game_state()
	_restore_opponents_ai()


# ============================ 配置 ============================

func _default_cfg() -> Dictionary:
	return {
		"version": 1,
		"own_role": "MainAtker",
		"lineup": "standard",
		"difficulty": "normal",
		"goal_type": "balls",
		"goal_value": 10,
		"line": "random",
		"hints": true,
		"best_combo": 0,
	}


func _load_config() -> void:
	_cfg = _default_cfg()
	if FileAccess.file_exists(CONFIG_PATH):
		var file := FileAccess.open(CONFIG_PATH, FileAccess.READ)
		if file != null:
			var parsed = JSON.parse_string(file.get_as_text())
			file.close()
			if parsed is Dictionary:
				for key in _cfg.keys():
					if parsed.has(key):
						_cfg[key] = parsed[key]
	_normalize_cfg()
	_apply_cfg_to_vars()


func _normalize_cfg() -> void:
	if not (str(_cfg.get("own_role", "")) in OWN_ROLE_KEYS):
		_cfg["own_role"] = "MainAtker"
	if not (str(_cfg.get("lineup", "")) in LINEUP_KEYS):
		_cfg["lineup"] = "standard"
	if not (str(_cfg.get("difficulty", "")) in DIFF_KEYS):
		_cfg["difficulty"] = "normal"
	if not (str(_cfg.get("goal_type", "")) in GOAL_KEYS):
		_cfg["goal_type"] = "balls"
	if not (str(_cfg.get("line", "")) in LINE_KEYS):
		_cfg["line"] = "random"
	_cfg["goal_value"] = clampi(int(_cfg.get("goal_value", 10)), 1, 3600)
	_cfg["hints"] = bool(_cfg.get("hints", true))
	_cfg["best_combo"] = maxi(0, int(_cfg.get("best_combo", 0)))


func _apply_cfg_to_vars() -> void:
	_own_role = str(_cfg["own_role"])
	_lineup = str(_cfg["lineup"])
	_difficulty = str(_cfg["difficulty"])
	_goal_type = str(_cfg["goal_type"])
	_goal_value = int(_cfg["goal_value"])
	_line = str(_cfg["line"])
	_hints = bool(_cfg["hints"])


func _save_config() -> void:
	var file := FileAccess.open(CONFIG_PATH, FileAccess.WRITE)
	if file == null:
		return
	file.store_string(JSON.stringify(_cfg, "\t"))
	file.close()


func _goal_default_value(goal_type: String) -> int:
	if goal_type == "time":
		return 60
	return 10


func _goal_value_valid(goal_type: String, value: int) -> bool:
	if goal_type == "endless":
		return true
	if goal_type == "time":
		return value >= 10 and value <= 3600
	return value >= 1 and value <= 999


func _goal_text() -> String:
	match _goal_type:
		"endless":
			return "无限连弹"
		"combo":
			return "连弹 %d 次" % _goal_value
		"balls":
			return "固定 %d 球" % _goal_value
		"time":
			return "固定 %d 秒" % _goal_value
	return "无限连弹"


func _lineup_roles() -> Array:
	match _lineup:
		"double_main":
			return ["SecondAtker", "MainAtker", "MainAtker"]
		"double_sub":
			return ["SecondAtker", "SubAtker", "SubAtker"]
		"all_main":
			return ["MainAtker", "MainAtker", "MainAtker"]
	return ["SecondAtker", "SubAtker", "MainAtker"]


# ============================ 首页入口 ============================

func _find_training_list():
	if not is_instance_valid(GameCanvs):
		return null
	var list = GameCanvs.find_child("训练List", true, false)
	if list == null or not is_instance_valid(list) or list.is_queued_for_deletion():
		return null
	return list


func _ensure_home_button() -> void:
	var list = _find_training_list()
	if list == null:
		return
	if list.get_node_or_null("BetterTrainingButton") != null:
		return
	var btn := Button.new()
	var script = load("res://Scene/sound_button.gd")
	if script != null:
		btn.set_script(script)
	btn.name = "BetterTrainingButton"
	btn.text = "弹反训练"
	btn.tooltip_text = "BetterTraining：真实发球、陪练真扣，练连续弹反"
	btn.custom_minimum_size = Vector2(0, 50)
	btn.pressed.connect(_on_home_training_pressed)
	var back = list.get_node_or_null("To开始游戏")
	list.add_child(btn)
	if back != null:
		list.move_child(btn, back.get_index())


func _on_home_training_pressed() -> void:
	if _session_active or _starting:
		return
	if Game.is_in_room or Game.is_online_game_started or Game.is_online or ReplayPlayer.is_playing:
		ShowMessage.show_message("联机或回放中不能进入弹反训练", "Normal", Color(0.55, 0.2, 0.2))
		return
	_open_settings()


# ============================ 设置面板 ============================

func _panel_style() -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.07, 0.09, 0.13, 0.97)
	style.border_color = Color(0.35, 0.78, 1.0, 0.5)
	style.set_border_width_all(2)
	style.set_corner_radius_all(10)
	style.content_margin_left = 24
	style.content_margin_right = 24
	style.content_margin_top = 18
	style.content_margin_bottom = 18
	return style


func _make_button(text: String, width: float = 0.0, callback: Callable = Callable()) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_size_override("font_size", 18)
	if width > 0.0:
		b.custom_minimum_size = Vector2(width, 44)
	if callback.is_valid():
		b.pressed.connect(callback)
	return b


func _make_option_row(vbox: VBoxContainer, label_text: String, items: Array, selected: int, callback: Callable) -> OptionButton:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	vbox.add_child(row)
	var lbl := Label.new()
	lbl.text = label_text
	lbl.custom_minimum_size = Vector2(128, 0)
	lbl.add_theme_font_size_override("font_size", 18)
	row.add_child(lbl)
	var opt := OptionButton.new()
	opt.focus_mode = Control.FOCUS_NONE
	opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	opt.custom_minimum_size = Vector2(0, 44)
	opt.add_theme_font_size_override("font_size", 18)
	for item in items:
		opt.add_item(str(item))
	opt.select(clampi(selected, 0, max(0, items.size() - 1)))
	if callback.is_valid():
		opt.item_selected.connect(callback)
	row.add_child(opt)
	return opt


func _open_settings() -> void:
	if _session_active or _starting:
		return
	if is_instance_valid(_settings_layer):
		return
	if not is_instance_valid(GameCanvs):
		return
	var root_view := get_tree().root
	_settings_layer = CanvasLayer.new()
	_settings_layer.name = "BT_SettingsLayer"
	_settings_layer.layer = 112
	root_view.add_child(_settings_layer)
	_settings_root = Control.new()
	_settings_root.name = "BT_SettingsRoot"
	_settings_root.mouse_filter = Control.MOUSE_FILTER_STOP
	_settings_layer.add_child(_settings_root)
	_settings_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.72)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	_settings_root.add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_settings_root.add_child(center)

	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(620, 0)
	panel.add_theme_stylebox_override("panel", _panel_style())
	center.add_child(panel)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 10)
	panel.add_child(vbox)

	var title := Label.new()
	title.text = "弹反训练"
	title.add_theme_font_size_override("font_size", 26)
	vbox.add_child(title)

	var sub := Label.new()
	sub.text = "每回合你发球；陪练接发、组织、真扣，你练连续弹反。"
	sub.add_theme_font_size_override("font_size", 15)
	sub.add_theme_color_override("font_color", Color(0.72, 0.8, 0.9))
	vbox.add_child(sub)

	_opt_own = _make_option_row(vbox, "我方角色", OWN_ROLE_LABELS, OWN_ROLE_KEYS.find(_own_role), Callable())
	_opt_lineup = _make_option_row(vbox, "陪练阵容", LINEUP_LABELS, LINEUP_KEYS.find(_lineup), Callable())
	_opt_goal = _make_option_row(vbox, "目标", GOAL_LABELS, GOAL_KEYS.find(_goal_type), _on_goal_option_changed)

	# 目标数值行
	var grow := HBoxContainer.new()
	grow.add_theme_constant_override("separation", 12)
	vbox.add_child(grow)
	var glbl := Label.new()
	glbl.text = "目标数值"
	glbl.custom_minimum_size = Vector2(128, 0)
	glbl.add_theme_font_size_override("font_size", 18)
	grow.add_child(glbl)
	_spin_goal = SpinBox.new()
	_spin_goal.focus_mode = Control.FOCUS_NONE
	_spin_goal.step = 1
	_spin_goal.custom_minimum_size = Vector2(160, 44)
	var le = _spin_goal.get_line_edit()
	if le != null:
		le.add_theme_font_size_override("font_size", 18)
	grow.add_child(_spin_goal)
	_goal_unit_label = Label.new()
	_goal_unit_label.text = ""
	_goal_unit_label.add_theme_font_size_override("font_size", 16)
	_goal_unit_label.add_theme_color_override("font_color", Color(0.72, 0.76, 0.84))
	grow.add_child(_goal_unit_label)

	_opt_diff = _make_option_row(vbox, "难度", DIFF_LABELS, DIFF_KEYS.find(_difficulty), Callable())
	_opt_line = _make_option_row(vbox, "落点偏好", LINE_LABELS, LINE_KEYS.find(_line), Callable())

	var hint_row := HBoxContainer.new()
	hint_row.add_theme_constant_override("separation", 12)
	vbox.add_child(hint_row)
	var hlbl := Label.new()
	hlbl.text = "辅助提示"
	hlbl.custom_minimum_size = Vector2(128, 0)
	hlbl.add_theme_font_size_override("font_size", 18)
	hint_row.add_child(hlbl)
	_chk_hints = CheckBox.new()
	_chk_hints.focus_mode = Control.FOCUS_NONE
	_chk_hints.text = "显示落点/球速提示"
	_chk_hints.button_pressed = _hints
	_chk_hints.add_theme_font_size_override("font_size", 17)
	hint_row.add_child(_chk_hints)

	var tip := Label.new()
	tip.text = "提示：当前游戏版本原生弹反门槛为球速 > %d；入门来球更靠站位、节奏更慢。" % int(_native_parry_min_speed())
	tip.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	tip.add_theme_font_size_override("font_size", 13)
	tip.add_theme_color_override("font_color", Color(0.62, 0.68, 0.78))
	vbox.add_child(tip)

	var buttons := HBoxContainer.new()
	buttons.alignment = BoxContainer.ALIGNMENT_END
	buttons.add_theme_constant_override("separation", 12)
	vbox.add_child(buttons)
	var reset_btn := _make_button("恢复默认", 120, _on_settings_reset)
	buttons.add_child(reset_btn)
	var cancel_btn := _make_button("取消", 100, _close_settings)
	buttons.add_child(cancel_btn)
	var start_btn := _make_button("开始训练", 140, _on_settings_start)
	start_btn.add_theme_color_override("font_color", Color(0.55, 0.95, 0.65))
	buttons.add_child(start_btn)

	_setup_goal_spin()


func _setup_goal_spin() -> void:
	if not is_instance_valid(_spin_goal):
		return
	var goal_type := _goal_type
	if is_instance_valid(_opt_goal):
		goal_type = GOAL_KEYS[clampi(_opt_goal.selected, 0, GOAL_KEYS.size() - 1)]
	if goal_type == "endless":
		_spin_goal.editable = false
		_spin_goal.min_value = 0
		_spin_goal.max_value = 0
		_spin_goal.value = 0
		_spin_goal.modulate = Color(1, 1, 1, 0.4)
	elif goal_type == "time":
		_spin_goal.editable = true
		_spin_goal.min_value = 10
		_spin_goal.max_value = 3600
		_spin_goal.value = clampi(_goal_value if _goal_type == "time" else 60, 10, 3600)
		_spin_goal.modulate = Color(1, 1, 1, 1)
	else:
		_spin_goal.editable = true
		_spin_goal.min_value = 1
		_spin_goal.max_value = 999
		_spin_goal.value = clampi(_goal_value if _goal_type != "time" else 10, 1, 999)
		_spin_goal.modulate = Color(1, 1, 1, 1)
	if is_instance_valid(_goal_unit_label):
		_goal_unit_label.text = GOAL_UNITS[clampi(GOAL_KEYS.find(goal_type), 0, GOAL_UNITS.size() - 1)]


func _on_goal_option_changed(_index: int) -> void:
	# 切换到不同目标时给出合理默认值
	_goal_type = GOAL_KEYS[clampi(_opt_goal.selected, 0, GOAL_KEYS.size() - 1)]
	_goal_value = _goal_default_value(_goal_type)
	_setup_goal_spin()


func _apply_settings_from_ui() -> void:
	if is_instance_valid(_opt_own):
		_cfg["own_role"] = OWN_ROLE_KEYS[clampi(_opt_own.selected, 0, OWN_ROLE_KEYS.size() - 1)]
	if is_instance_valid(_opt_lineup):
		_cfg["lineup"] = LINEUP_KEYS[clampi(_opt_lineup.selected, 0, LINEUP_KEYS.size() - 1)]
	if is_instance_valid(_opt_diff):
		_cfg["difficulty"] = DIFF_KEYS[clampi(_opt_diff.selected, 0, DIFF_KEYS.size() - 1)]
	if is_instance_valid(_opt_line):
		_cfg["line"] = LINE_KEYS[clampi(_opt_line.selected, 0, LINE_KEYS.size() - 1)]
	if is_instance_valid(_opt_goal):
		_cfg["goal_type"] = GOAL_KEYS[clampi(_opt_goal.selected, 0, GOAL_KEYS.size() - 1)]
	if is_instance_valid(_spin_goal) and _cfg["goal_type"] != "endless":
		_cfg["goal_value"] = int(_spin_goal.value)
	if is_instance_valid(_chk_hints):
		_cfg["hints"] = _chk_hints.button_pressed
	_goal_type = str(_cfg["goal_type"])
	if not _goal_value_valid(_goal_type, int(_cfg["goal_value"])):
		_cfg["goal_value"] = _goal_default_value(_goal_type)
	_normalize_cfg()
	_apply_cfg_to_vars()


func _on_settings_reset() -> void:
	_cfg = _default_cfg()
	_cfg["best_combo"] = int(_load_best_combo())
	_apply_cfg_to_vars()
	if is_instance_valid(_opt_own):
		_opt_own.select(OWN_ROLE_KEYS.find(_own_role))
	if is_instance_valid(_opt_lineup):
		_opt_lineup.select(LINEUP_KEYS.find(_lineup))
	if is_instance_valid(_opt_goal):
		_opt_goal.select(GOAL_KEYS.find(_goal_type))
	if is_instance_valid(_opt_diff):
		_opt_diff.select(DIFF_KEYS.find(_difficulty))
	if is_instance_valid(_opt_line):
		_opt_line.select(LINE_KEYS.find(_line))
	if is_instance_valid(_chk_hints):
		_chk_hints.button_pressed = _hints
	_setup_goal_spin()


func _load_best_combo() -> int:
	if FileAccess.file_exists(CONFIG_PATH):
		var f := FileAccess.open(CONFIG_PATH, FileAccess.READ)
		if f != null:
			var parsed = JSON.parse_string(f.get_as_text())
			f.close()
			if parsed is Dictionary:
				return maxi(0, int(parsed.get("best_combo", 0)))
	return 0


func _on_settings_start() -> void:
	_apply_settings_from_ui()
	_save_config()
	_close_settings()
	_start_training()


func _close_settings() -> void:
	if is_instance_valid(_settings_layer):
		_settings_layer.queue_free()
	_settings_layer = null
	_settings_root = null
	_opt_own = null
	_opt_lineup = null
	_opt_goal = null
	_opt_diff = null
	_opt_line = null
	_chk_hints = null
	_spin_goal = null
	_goal_unit_label = null


# ============================ 训练启动/收尾 ============================

func _start_training() -> void:
	if _starting or _session_active:
		return
	if _own_role == "":
		_apply_cfg_to_vars()
	_ensure_services()
	_starting = true
	_training_established = false
	_remember_and_limit_training_match_settings()

	if not Game.is_in_room and not Game.is_online_game_started and not Game.is_online:
		# 记录需要恢复的全局状态
		_saved_game = {
			"can_score_change": RoundManager.can_score_change,
			"static_team": RoundManager.static_team,
			"skip_fall_delay": Game.skip_fall_delay,
			"game_mod": Game.game_mod,
			"paused": Game.is_stop,
		}
		Game.is_stop = false
		await Game.start_game("Train")
		if not is_instance_valid(self):
			return
		if OS.get_environment("CV_BT_DEBUG") == "1":
			print(TAG, " start_game done, state=", GameCanvs.state, " started=", Game.is_game_started)
		Game.game_mod = Game.GameMod.STATIC
		await LevelManager.clear_player()
		if OS.get_environment("CV_BT_DEBUG") == "1":
			print(TAG, " roles own=", [_own_role], " lineup=", _lineup_roles())
		# 0.73 后排按队员 rank/index 划分：把真人放在 team1 首位，保证后排规则启用时你仍是前排（可平扣/完美拦网）。
		var own_key: String = _own_role if _own_role in OWN_ROLE_KEYS else "MainAtker"
		var t1_order: Array = [own_key]
		for role in ["SecondAtker", "SubAtker", "MainAtker"]:
			if not t1_order.has(role):
				t1_order.append(role)
		for role in t1_order:
			LevelManager.load_new_player(1, str(role))
		for role in _lineup_roles():
			LevelManager.load_new_player(2, str(role))
		if OS.get_environment("CV_BT_DEBUG") == "1":
			print(TAG, " loaded teams: t1=", Game.teams[1].players.size() if Game.teams.has(1) else -1, " t2=", Game.teams[2].players.size() if Game.teams.has(2) else -1, " keys=", Game.teams.keys())
			for k in Game.teams.keys():
				var tm = Game.teams[k]
				print(TAG, "  team[", k, "] valid=", is_instance_valid(tm), " path=", tm.get_path() if is_instance_valid(tm) else "-", " children=", tm.get_child_count() if is_instance_valid(tm) else -1, " players=", tm.players.size() if is_instance_valid(tm) else -1)
		if not Game.teams.has(1) or not Game.teams.has(2) or Game.teams[1].players.is_empty() or Game.teams[2].players.size() < 1:
			_starting = false
			_restore_game_state()
			print(TAG, " 训练场景加载失败")
			ShowMessage.show_message("训练场景加载失败", "Normal", Color(0.55, 0.2, 0.2))
			return
		_trainee = null
		for p in Game.teams[1].players:
			if p != null and str(p.player_name) == _own_role:
				_trainee = p
				break
		if _trainee == null:
			_trainee = Game.teams[1].players[0]
		_trainee_team = Game.teams[1]
		_opp_team = Game.teams[2]
		_opponents = _opp_team.players.duplicate()
		_helpers = []
		for p in Game.teams[1].players:
			if p != _trainee:
				_helpers.append(p)
		_setup_helpers()
		Game.game_mod = Game.GameMod.STATIC
		for p in Game.players:
			if p != null and is_instance_valid(p):
				p.is_local = true
				p.vis = true
		for p in _opponents:
			p.state = Player.State.AI
			p.action_node.ai_enabled = false
			p.is_defend = false
			p.move_dir = 0
		for p in _helpers:
			if p != null and is_instance_valid(p):
				p.state = Player.State.AI
				p.action_node.ai_enabled = false
				p.is_defend = false
				p.move_dir = 0
		_trainee.is_defend = false
		Game.cur_player = _trainee
		RoundManager.can_score_change = false
		RoundManager.static_team = _trainee_team
		Game.skip_fall_delay = true

		# 初始化会话统计
		_reset_session_stats()
		_elapsed = 0.0
		_paused = false
		Game.is_stop = false
		_waiting_round_reset = false
		_round_ended_captured = false

		_connect_signals()
		_ensure_services()
		_director.setup(_trainee, _opponents, _opp_team, _cfg)

		# 让玩家发球，重置全场站位
		_trainee_team.serve_index = _trainee.get_index() - 1
		RoundManager.servicer = _trainee
		if _director != null:
			_director.reset_for_round()
		_serve_phase_reset()

		_show_hud()
		_refresh_hud()
		_toast("先发球：松手抛球，再起跳平扣", Color(0.75, 0.9, 1.0))

		_session_active = true
		_session_finished = false
		_training_established = true
		_starting = false
		print(TAG, " 弹反训练开始：角色=", _own_role, " 阵容=", _lineup, " 目标=", _goal_text())


func _serve_phase_reset() -> void:
	_opp_spike_pending = false
	_opp_spike_player = null
	_opp_opportunity_active = false
	_opp_press_count = 0
	_opp_early_press_count = 0
	_opp_press_reason = ""
	_opp_in_range_seen = false
	_opp_other_touch = false
	_opp_perfect_touch = false
	_prev_swing_playing = false


func _setup_helpers() -> void:
	_near_helper = null
	_deep_helper = null
	var sorted: Array = []
	for p in _helpers:
		sorted.append(p)
	sorted.sort_custom(func(a, b):
		var aset: bool = str(a.player_name) == "SecondAtker"
		var bset: bool = str(b.player_name) == "SecondAtker"
		if aset != bset:
			return aset
		return float(a.set_ball_order) > float(b.set_ball_order)
	)
	if sorted.size() >= 1:
		_near_helper = sorted[0]
	if sorted.size() >= 2:
		_deep_helper = sorted[1]


func _helper_reserve_x(p) -> float:
	var ps: float = -float(_trainee.team_dir)
	if p == _near_helper:
		return ps * 150.0
	return ps * 780.0


## 0.72.10 起，完美拦网成功后球有 0.6s 不能垫球的锁；旧版无此方法。
func _dig_locked(ball) -> bool:
	return ball != null and is_instance_valid(ball) \
		and ball.has_method("is_perfect_block_dig_locked") \
		and bool(ball.is_perfect_block_dig_locked())


func _helper_move(p, target_x: float, allow_dash: bool = true) -> void:
	if p == null or not is_instance_valid(p):
		return
	if p.has_method("can_block_by_rule") and not bool(p.can_block_by_rule()):
		# 0.73 后排 helper 不进入贴网拦网姿态区（避免地面接球时被吹后排拦网犯规）。
		var hps: float = -float(_trainee.team_dir)
		target_x = hps * clampf(hps * target_x, TRAIN_BACK_ROW_SAFE_X, 870.0)
	var diff: float = target_x - p.global_position.x
	if absf(diff) <= 8.0:
		p.move_dir = 0
	else:
		p.move_dir = 1 if diff > 0.0 else -1
	if allow_dash and absf(diff) > 170.0 and p.is_on_floor() and p.can_dash and not p.is_hit:
		p.dash(Vector2(1.0 if diff > 0.0 else -1.0, 0.0))


func _tick_helpers(ball) -> void:
	if _helpers.is_empty() or _traj_script == null:
		return
	var _perf_t0: int = Time.get_ticks_usec()
	var ps: float = -float(_trainee.team_dir)
	for p in _helpers:
		if p != null and is_instance_valid(p):
			p.is_defend = false

	var landing_x: float = NAN
	var active_loose: bool = ball.belonging == _trainee_team and not bool(ball.is_service) \
		and not bool(ball.disable) and not bool(ball.is_falled) and bool(_trainee.is_hit)
	# 对方来球（陪练扣球/处理球）飞向我方半场：己方人机要像正常队伍一样在地面接一传。
	# 只接“不在真人 trainee 防守区”的球；落点在 trainee 附近 200px 内仍留给 trainee 弹反/接球。
	var incoming: bool = ball.belonging != _trainee_team and not bool(ball.is_service) \
		and not bool(ball.disable) and not bool(ball.is_falled) and not bool(_trainee.is_hit) \
		and ball.atker != null and is_instance_valid(ball.atker) and ball.atker.team == _opp_team
	# 只在球回到我方半场（或贴网）时才预演落点；球飞向对方半场时不再每 3 帧重算。
	var near_own: bool = float(ball.global_position.x) * ps > -40.0
	var want_pred: bool = active_loose or (incoming and (float(ball.velocity.x) * ps > 0.0 or near_own))
	if want_pred:
		var frame: int = Engine.get_physics_frames()
		if (_helper_pred_frame < 0 or frame - _helper_pred_frame >= 6):
			_helper_pred_frame = frame
			_helper_pred_lx = NAN
			var pred = _traj_script.predict_ball(ball)
			if pred is Dictionary and not pred.is_empty() and not bool(pred.get("hit_net", false)):
				var lx = pred.get("landing_x", NAN)
				if lx != null and not is_nan(float(lx)):
					_helper_pred_lx = float(lx)
		landing_x = _helper_pred_lx
	else:
		_helper_pred_frame = -1
		_helper_pred_lx = NAN
	var need_rescue: bool = active_loose and near_own and (is_nan(landing_x) or landing_x * ps > 0.0)
	var need_first_touch: bool = incoming and not is_nan(landing_x) and landing_x * ps > 0.0 \
		and absf(landing_x - float(_trainee.global_position.x)) > 200.0
	if need_rescue or need_first_touch:
		var tx: float = landing_x if not is_nan(landing_x) else float(ball.global_position.x)
		tx = ps * clampf(ps * tx, 30.0, 870.0)
		var best = null
		var best_t := INF
		for p in _helpers:
			if p == null or not is_instance_valid(p):
				continue
			if p.is_hit or p.is_dig_cd:
				continue
			var t: float = absf(p.global_position.x - tx) / maxf(float(p.move_speed), 1.0)
			if t < best_t:
				best_t = t
				best = p
		for p in _helpers:
			if p == null or not is_instance_valid(p):
				continue
			if p == best:
				_helper_move(p, tx, true)
			else:
				_helper_move(p, _helper_reserve_x(p), true)
		var frame_now: int = Engine.get_physics_frames()
		var can_try: bool = frame_now - _helper_last_dig_frame >= 6 or best != _helper_last_dig_helper
		if best != null and best.is_on_floor() and best.is_in_atk_area and best.is_ball_in_area \
				and not best.is_hit and not best.is_dig_cd and can_try and not _dig_locked(ball):
			_helper_last_dig_frame = frame_now
			_helper_last_dig_helper = best
			if need_first_touch and OS.get_environment("CV_BT_DEBUG") == "1":
				print(TAG, " helper first-touch ground ", best.player_name, " ball=", ball.global_position, " land=", landing_x)
			_helper_rescue_dig(best, ball)
	else:
		for p in _helpers:
			if p != null and is_instance_valid(p):
				_helper_move(p, _helper_reserve_x(p), true)
	_helper_perf_usec += Time.get_ticks_usec() - _perf_t0
	_helper_perf_frames += 1
	if _helper_perf_frames >= 120:
		if OS.get_environment("CV_BT_PERF") == "1":
			print(TAG, " helper perf avg_us=", "%.1f" % (float(_helper_perf_usec) / float(_helper_perf_frames)), " frames=", _helper_perf_frames)
		_helper_perf_usec = 0
		_helper_perf_frames = 0


func _helper_rescue_dig(helper, ball) -> void:
	if _dig_locked(ball):
		return
	var ps: float = -float(_trainee.team_dir)
	var sign_opp: float = -ps
	# 尽量送到对方后场：陪练从后场接发/组织，攻手能拿到足够高的击球点，
	# 扣球线路和速度才和正常发球接发后的进攻一致。
	# 每帧只试 2 个目标（原来同帧 5 次完整预演是卡顿主因），其余交给下一帧/安全球。
	for mag in [780.0, 320.0]:
		var target_x: float = sign_opp * float(mag)
		var res = _traj_script.solve_custom_dig(
			ball.global_position, ball.velocity, ball.shooter != null,
			float(helper.final_set_force), float(helper.team_dir), target_x,
			{"desired_peak": 240.0, "min_peak": 100.0, "max_time": 2.9, "min_x": 30.0, "max_x": 880.0}
		)
		if res is Dictionary and bool(res.get("ok", false)):
			# 只有球已经越过球网落在对面半场才算成功送过网
			if float(res.get("landing_x", 0.0)) * sign_opp > 20.0:
				if OS.get_environment("CV_BT_DEBUG") == "1":
					print(TAG, " helper rescue ", helper.player_name, " pos=", helper.global_position, " target=", target_x, " res=", res)
				helper.dig_rpc(0, false, Vector2(res["dir"]), float(res["length"]))
				return
	if OS.get_environment("CV_BT_DEBUG") == "1":
		print(TAG, " helper rescue solver failed ", helper.player_name, " pos=", helper.global_position, " ball=", ball.global_position)
	# 兜底不再用 DIG_ATK（攻击动作把球直接打过网）；改安全高球往对方方向，
	# 过网/留本方都由同一套真实物理决定，符合“任何兜底不得变成第二触直接过网”。
	helper.dig_rpc(0, false, Vector2(sign_opp * 0.45, -0.90).normalized(), 0.70)


func _reset_session_stats() -> void:
	_elapsed = 0.0
	_rounds_completed = 0
	_parries = 0
	_opportunities = 0
	_other_digs = 0
	_protects = 0
	_perfect_blocks = 0
	_misses = 0
	_system_errors = 0
	_serve_errors = 0
	_combo = 0
	_best_combo = 0
	_reaction_total = 0.0
	_reaction_count = 0
	_defend_counted_perfect_frame = -1
	_opp_perfect_touch = false
	_reasons = {}
	for key in REASON_KEYS:
		_reasons[key] = 0


func _connect_signals() -> void:
	_disconnect_signals()
	if _trainee != null and is_instance_valid(_trainee):
		_add_conn(_trainee.on_atk_add_force, _on_trainee_atk_force)
		_add_conn(_trainee.on_player_dig, _on_trainee_dig)
		_add_conn(_trainee.on_defended, _on_trainee_defended)
		if _trainee.has_signal("on_perfect_block_result"):
			_add_conn(_trainee.on_perfect_block_result, _on_trainee_perfect_block)
	for p in _opponents:
		if p != null and is_instance_valid(p):
			_add_conn(p.on_atk_add_force, _on_opponent_atk_force.bind(p))
			_add_conn(p.on_player_dig, _on_opponent_dig.bind(p))
	_add_conn(RoundManager.on_round_change, _on_round_change)
	_add_conn(Game.match_settings_changed, _on_game_match_settings_changed)


func _add_conn(sig: Signal, cb: Callable) -> void:
	if not sig.is_connected(cb):
		sig.connect(cb)
	_conns.append({"sig": sig, "cb": cb})


func _disconnect_signals() -> void:
	for c in _conns:
		var sig = c.get("sig")
		var cb = c.get("cb")
		if sig != null and sig.is_connected(cb):
			sig.disconnect(cb)
	_conns.clear()


# ============================ 0.73 训练设置策略 ============================

func _in_training_settings_context() -> bool:
	if not is_instance_valid(GameCanvs):
		return false
	if not (_session_active or _session_finished or _training_established or _starting):
		return false
	return LevelManager.is_practice_mode() or str(LevelManager.state) == "Train"


func _training_match_policy_patch(values: Dictionary = {}) -> Dictionary:
	var cur: Dictionary = values
	if cur.is_empty() and is_instance_valid(Game) and Game.match_settings != null:
		cur = Game.get_match_settings_data()
	var patch: Dictionary = {}
	if cur.is_empty():
		return patch
	# Trajectory 与训练站位按默认场地/网高/球大小标定，训练中固定为 1.0。
	for key in ["court_size_factor", "net_height_factor", "ball_size_factor"]:
		if not is_equal_approx(float(cur.get(key, 1.0)), 1.0):
			patch[key] = 1.0
	# 每回合必须由真人发球；发球轮转会换发球人并打乱训练站位。
	if bool(cur.get("serve_rotation", false)):
		patch["serve_rotation"] = false
	# 3 人制训练至少保留 2 名前排（1 人接应/1 人网口攻）；更高后排人数不支持。
	if int(cur.get("back_row_count", 0)) > TRAIN_BACK_ROW_MAX:
		patch["back_row_count"] = TRAIN_BACK_ROW_MAX
	# 0.73.2+ 新增弹反禁区：训练期间必须为 0 才能练所有来球；0.73.1 无此键，绝不向旧版发送未知键。
	if cur.has("no_parry_zone_percent") and int(cur.get("no_parry_zone_percent", 0)) != 0:
		patch["no_parry_zone_percent"] = 0
	return patch


func _apply_match_policy_patch(patch: Dictionary) -> bool:
	if patch.is_empty():
		return false
	_settings_guard_busy = true
	var res = Game.apply_match_settings(patch)
	_settings_guard_busy = false
	var ok: bool = res is Dictionary and bool(res.get("succeed", false))
	if OS.get_environment("CV_BT_DEBUG") == "1":
		print(TAG, " match settings policy patch=", patch, " result=", res)
	return ok


func _remember_and_limit_training_match_settings() -> void:
	_saved_match_overrides = {}
	if not is_instance_valid(Game) or Game.match_settings == null:
		return
	var cur: Dictionary = Game.get_match_settings_data()
	var patch: Dictionary = _training_match_policy_patch(cur)
	if patch.is_empty():
		return
	for key in patch.keys():
		_saved_match_overrides[key] = cur.get(key)
	_apply_match_policy_patch(patch)


func _restore_training_match_settings() -> void:
	if _saved_match_overrides.is_empty():
		return
	var patch: Dictionary = _saved_match_overrides.duplicate()
	_saved_match_overrides = {}
	if not is_instance_valid(Game) or Game.match_settings == null:
		return
	_apply_match_policy_patch(patch)


func _apply_train_match_policy(notify: bool) -> bool:
	if _settings_guard_busy or not is_instance_valid(Game) or Game.match_settings == null:
		return false
	var patch: Dictionary = _training_match_policy_patch(Game.get_match_settings_data())
	if patch.is_empty():
		return false
	var ok: bool = _apply_match_policy_patch(patch)
	if ok and notify:
		_toast("训练限制：场地/网高/球大小 1.0、发球轮转关、后排≤1、弹反禁区 0%，已自动限制", Color(1.0, 0.82, 0.48))
	return ok


func _on_game_match_settings_changed(_settings: Dictionary) -> void:
	if _settings_guard_busy or not _in_training_settings_context():
		return
	_apply_train_match_policy(true)


func _visible_match_panel():
	if not is_instance_valid(GameCanvs):
		return null
	var panel = GameCanvs.get("_match_setting_panel")
	if panel != null and is_instance_valid(panel) and bool(panel.get("visible")):
		return panel
	return null


func _apply_match_panel_limits() -> void:
	var panel = _visible_match_panel()
	if panel == null:
		_restore_match_panel_limits()
		return
	_limited_match_panel = panel
	var tip := "弹反训练兼容限制（见状态栏）"
	for prop in ["court_size_spin", "net_height_spin", "ball_size_spin"]:
		var sp = panel.get(prop)
		if sp != null:
			sp.editable = false
			sp.modulate.a = 0.55
			sp.tooltip_text = tip
	var rot = panel.get("rotation_check")
	if rot != null:
		rot.disabled = true
		rot.modulate.a = 0.55
		rot.tooltip_text = tip
	var br = panel.get("back_row_spin")
	if br != null:
		br.max_value = float(TRAIN_BACK_ROW_MAX)
		if float(br.value) > float(TRAIN_BACK_ROW_MAX):
			br.value = float(TRAIN_BACK_ROW_MAX)
		br.editable = false
		br.modulate.a = 0.55
		br.tooltip_text = "弹反训练最多 1 名后排（至少 2 名前排）"
	# 0.73.2+ 弹反禁区（0.73.1 面板没有此控件，get 返回 null 自动跳过）。
	var np = panel.get("no_parry_zone_spin")
	if np != null:
		np.value = 0.0
		np.editable = false
		np.modulate.a = 0.55
		np.tooltip_text = "弹反训练不启用弹反禁区（固定 0%）"
	var status = panel.get("status_label")
	if status != null and str(status.text) == "":
		status.text = MATCH_PANEL_NOTE


func _restore_match_panel_limits() -> void:
	var panel = _limited_match_panel
	_limited_match_panel = null
	if panel == null or not is_instance_valid(panel):
		return
	for prop in ["court_size_spin", "net_height_spin", "ball_size_spin", "back_row_spin", "no_parry_zone_spin"]:
		var sp = panel.get(prop)
		if sp != null:
			sp.modulate.a = 1.0
			sp.tooltip_text = ""
	var rot = panel.get("rotation_check")
	if rot != null:
		rot.modulate.a = 1.0
		rot.tooltip_text = ""
	var br = panel.get("back_row_spin")
	if br != null:
		br.max_value = 6.0
	var status = panel.get("status_label")
	if status != null and str(status.text) == MATCH_PANEL_NOTE:
		status.text = ""
	if panel.has_method("_refresh_permissions"):
		panel.call("_refresh_permissions")


func _restore_game_state() -> void:
	_restore_training_match_settings()
	if _saved_game.is_empty():
		return
	RoundManager.can_score_change = bool(_saved_game.get("can_score_change", true))
	RoundManager.static_team = _saved_game.get("static_team", null)
	Game.skip_fall_delay = bool(_saved_game.get("skip_fall_delay", false))
	var gm = _saved_game.get("game_mod", Game.GameMod.VAR)
	Game.game_mod = gm
	_saved_game = {}


func _restore_opponents_ai() -> void:
	for p in _opponents:
		if p != null and is_instance_valid(p):
			if p.get_node_or_null("ActionNode") != null:
				p.action_node.ai_enabled = true
			p.state = Player.State.AI
			p.move_dir = 0
	for p in _helpers:
		if p != null and is_instance_valid(p):
			if p.get_node_or_null("ActionNode") != null:
				p.action_node.ai_enabled = true
			p.state = Player.State.AI
			p.move_dir = 0
	_opponents.clear()
	_helpers.clear()
	_near_helper = null
	_deep_helper = null
	_trainee = null
	_trainee_team = null
	_opp_team = null


func _stop_training(go_home: bool, open_settings: bool) -> void:
	var was_active := _session_active or _session_finished
	_session_active = false
	_session_finished = false
	_training_established = false
	_starting = false
	_disconnect_signals()
	if _director != null:
		_director.stop()
	_paused = false
	Game.is_stop = false
	_destroy_hud()
	_close_summary()
	_close_settings()
	_restore_match_panel_limits()
	_restore_game_state()
	_restore_opponents_ai()
	if was_active and go_home and is_instance_valid(GameCanvs) and Game.is_game_started:
		_open_settings_after_home = open_settings
		# 不调用 Game.begin_replay_session()：它会把 in_replay_session 置 true，
		# ReplayRecorder 在 back_title 时会把训练录像当成“回放会话”丢弃；训练录像要能保存。
		Game.back_title()


func _finish_session(reason: String) -> void:
	if not _session_active or _session_finished:
		return
	_session_active = false
	_session_finished = true
	if _director != null:
		_director.stop()
	if _best_combo > int(_cfg.get("best_combo", 0)):
		_cfg["best_combo"] = _best_combo
		_save_config()
	Game.is_stop = true
	_show_summary(reason)


# ============================ 统计与机会追踪 ============================

func _native_parry_min_speed() -> float:
	# 0.73.2+ 原生 Player.PARRY_MIN_BALL_SPEED=2000；0.73.1 及更早为旧阈值 1500。用脚本常量表探测，避免旧版缺常量导致编译错误。
	var scr = null
	if _trainee != null and is_instance_valid(_trainee):
		scr = _trainee.get_script()
	if scr == null:
		scr = load("res://Unit/Player/player.gd")
	if scr != null:
		var constants: Dictionary = scr.get_script_constant_map()
		if constants.has("PARRY_MIN_BALL_SPEED"):
			return float(constants["PARRY_MIN_BALL_SPEED"])
	return 1500.0


func _trainee_parry_state(ball) -> Dictionary:
	var threshold: float = _native_parry_min_speed()
	var state := {"parry_ball": false, "forbidden": false, "threshold": threshold}
	if _trainee == null or not is_instance_valid(_trainee) or ball == null or not is_instance_valid(ball):
		return state
	if _trainee.has_method("is_parry_ball"):
		var pb: bool = bool(_trainee.is_parry_ball(ball))
		state["parry_ball"] = pb
		if pb and _trainee.has_method("is_parry_forbidden"):
			state["forbidden"] = bool(_trainee.is_parry_forbidden(ball))
		return state
	# 0.73.1 及更早：原生 atk_add_force 的旧判定为对手击球且 ball.speed > 1500；没有弹反禁区。
	var shooter_ok: bool = ball.shooter != null and is_instance_valid(ball.shooter) and ball.shooter.team != _trainee.team
	state["parry_ball"] = shooter_ok and float(ball.speed) > 1500.0
	return state


func _trainee_can_native_parry(ball) -> bool:
	var state: Dictionary = _trainee_parry_state(ball)
	return bool(state.get("parry_ball", false)) and not bool(state.get("forbidden", false))


func _on_trainee_atk_force(_type: int, _force) -> void:
	if not _session_active:
		return
	_suppress_slowmo()
	if _trainee == null or not is_instance_valid(_trainee):
		return
	var value := float(_trainee.cur_atk_value)
	# 只认原生真正进入弹反分支后的 5000000 哨兵：0.73.2 在速度不足（普通击球）或禁区内（提前 return，不发射本信号）都不会置该值。
	# 不能在信号回调里复查球速：原生弹反分支已把 ball.velocity 清零，速度门槛必须在攻击前判断（机会/提示/导演出手处）。
	if absf(value - PARRY_VALUE) < 1.0:
		_on_parry_success()


func _on_parry_success() -> void:
	if not _opp_opportunity_active:
		# 仍计为一次弹反；机会数至少不落后于成功数
		_opportunities += 1
	_parries += 1
	_combo += 1
	if _combo > _best_combo:
		_best_combo = _combo
	var now := Time.get_ticks_msec()
	if _opp_opportunity_active:
		var ms: int = maxi(0, now - _opp_start_ms)
		_reaction_total += float(ms)
		_reaction_count += 1
		_last_parry_ms = now
	_opp_opportunity_active = false
	_opp_other_touch = false
	_opp_perfect_touch = false
	_opp_spike_pending = false
	_toast("弹反成功 +1", Color(0.55, 1.0, 0.65))
	_refresh_hud()
	if _goal_type == "combo" and _combo >= _goal_value:
		_finish_session("goal")


func _on_trainee_dig(_type: int, _is_cancel: bool, _angle: Vector2, _length: float) -> void:
	if not _session_active:
		return
	_suppress_slowmo()
	var ball = RoundManager.ball
	if ball == null or bool(ball.is_service):
		return
	_other_digs += 1
	if _opp_opportunity_active:
		_opp_other_touch = true
		_opp_perfect_touch = false
	_refresh_hud()


func _on_trainee_defended() -> void:
	if not _session_active:
		return
	# 这是新的防守触球：先清掉上一拍的完美拦网保护标记；若本次随后确认为完美拦网，会在回调里重新置位。
	_opp_perfect_touch = false
	_suppress_slowmo()
	var ball = RoundManager.ball
	if ball == null or bool(ball.is_service):
		return
	_protects += 1
	# 完美拦网同样先发 on_defended；记下帧号，待随后的 on_perfect_block_result(true) 转为“完美拦网”。
	_defend_counted_perfect_frame = Engine.get_physics_frames()
	if _opp_opportunity_active:
		_opp_other_touch = true
	_refresh_hud()


## 0.72.10 原生完美拦网是防守成功，不算攻球弹反（cur_atk_value 不会变 5000000）。
## 不把它计入 _parries；将同一次碰撞中 on_defended 先记的保护改记到独立的完美拦网，避免双计。
func _on_trainee_perfect_block(success: bool) -> void:
	if not _session_active or not success:
		return
	_suppress_slowmo()
	if _defend_counted_perfect_frame == Engine.get_physics_frames():
		_protects = maxi(0, _protects - 1)
		_defend_counted_perfect_frame = -1
	_perfect_blocks += 1
	if _opp_opportunity_active:
		# 用户口径：完美拦网成功保留当前连弹（不计攻球弹反、不 +1、不清零），待球回陪练半场时结束本拍机会。
		_opp_perfect_touch = true
	_refresh_hud()


func _on_opponent_atk_force(type: int, _force, p) -> void:
	# 陪练的扣球（平扣/钉地板）出球时记录；HighPass/HighUnPass 是传球不算
	_suppress_slowmo()
	if type == 3 or type == 4:
		return
	var ball = RoundManager.ball
	if ball == null:
		return
	if ball.shooter != p:
		return
	_opp_spike_pending = true
	_opp_spike_player = p
	_opp_early_press_count = 0
	_opp_press_count = 0
	_opp_press_reason = ""
	_opp_in_range_seen = false
	_opp_other_touch = false
	_opp_perfect_touch = false
	if _opp_opportunity_active:
		# 上一拍机会没有结算就来了下一拍：按未弹反结束
		if not _opp_other_touch:
			_opportunities = maxi(_parries + _misses, _opportunities)
		_opp_opportunity_active = false


func _on_opponent_dig(_type: int, _is_cancel: bool, _angle: Vector2, _length: float, _p) -> void:
	_suppress_slowmo()


func _poll_trainee_swing(ball) -> void:
	# 同时覆盖键盘与触屏：只要玩家的 Atk 动画开始，就记为一次挥拍/按键。
	if _trainee == null or not is_instance_valid(_trainee):
		return
	var ap = _trainee.animation_player
	var playing: bool = ap != null and ap.is_playing() and str(ap.current_animation) == "Atk"
	var started: bool = playing and not _prev_swing_playing
	_prev_swing_playing = playing
	if not started:
		return
	if not (_opp_opportunity_active or _opp_spike_pending):
		return
	if not _opp_opportunity_active:
		_opp_early_press_count += 1
		_opp_press_reason = "early"
		return
	_opp_press_count += 1
	var in_range: bool = bool(_trainee.is_in_atk_area) and bool(_trainee.is_ball_in_area)
	if in_range:
		_opp_press_reason = "late"
	else:
		var bx: float = ball.global_position.x
		var trainee_side: float = -float(_trainee.team_dir)
		var on_player_side: bool = bx * trainee_side > 0.0
		if on_player_side and absf(bx - float(_trainee.global_position.x)) < 160.0:
			_opp_press_reason = "far"
		else:
			_opp_press_reason = "early"


func _update_opportunity(ball) -> void:
	if not _opp_opportunity_active:
		if _opp_spike_pending and ball.belonging == _opp_team and int(ball.hit_times) >= 3 \
				and ball.shooter != null and ball.shooter.team == _opp_team \
				and _trainee_can_native_parry(ball) and not bool(ball.is_falled) \
				and float(ball.global_position.x) * (-float(_trainee.team_dir)) > 0.0:
			_opp_opportunity_active = true
			_opportunities += 1
			_opp_start_ms = Time.get_ticks_msec()
			_opp_press_count = _opp_early_press_count
			_opp_spike_pending = false
			_opp_in_range_seen = false
			_opp_perfect_touch = false
		return

	# 机会持续中
	if not _opp_in_range_seen and bool(_trainee.is_in_atk_area) and bool(_trainee.is_ball_in_area):
		_opp_in_range_seen = true

	# 玩家把球送回陪练半场：完美拦网保留连弹；空摘/保护等普通接法则仍中断连弹。
	if ball.belonging != _opp_team and float(ball.global_position.x) * float(_trainee.team_dir) > 10.0:
		if _opp_perfect_touch:
			_opp_opportunity_active = false
			_opp_other_touch = false
			_opp_perfect_touch = false
			_refresh_hud()
		elif _opp_other_touch:
			_opp_opportunity_active = false
			if _combo > 0:
				_combo = 0
				_toast("未弹反，连弹中断", Color(1.0, 0.8, 0.5))
			_refresh_hud()
		elif float(ball.global_position.x) * float(_opp_team.team_dir) < 0.0:
			# 没碰球却回到了陪练半场（极少见，例如擦网）——本拍机会失去
			_opp_opportunity_active = false
			_opp_perfect_touch = false
			if _combo > 0:
				_combo = 0
			_refresh_hud()


func _on_round_change() -> void:
	if not _session_active or _waiting_round_reset:
		return
	# 固定让玩家成为下一回合发球人（static_team 的 change_server 会轮转发球）
	if _trainee_team != null and _trainee != null and is_instance_valid(_trainee_team) and is_instance_valid(_trainee):
		_trainee_team.serve_index = _trainee.get_index() - 1
	_waiting_round_reset = true
	_resolve_round_end()
	if _director != null:
		_director.reset_for_round()


func _resolve_round_end() -> void:
	var ball = RoundManager.ball
	if ball == null:
		return
	var lx: float = float(ball.global_position.x)
	var ground_size: float = float(_trainee_team.ground_size)
	var in_court: bool = absf(lx) <= ground_size + 1.0
	var on_player_side: bool = lx * (-float(_trainee.team_dir)) > 0.0
	var was_service: bool = bool(ball.is_service)
	var last_team_id := -1
	if ball.atker != null and is_instance_valid(ball.atker) and ball.atker.team != null:
		last_team_id = int(ball.atker.team.id)
	elif ball.belonging != null:
		last_team_id = int(ball.belonging.id)

	var outcome := ""
	var reason := ""
	if was_service and last_team_id != 2:
		if not on_player_side and in_court:
			outcome = "system"
		else:
			outcome = "serve_error"
	else:
		if not in_court:
			if last_team_id == 1:
				outcome = "player"
				reason = "out"
			else:
				outcome = "system"
		elif on_player_side:
			if last_team_id == 2:
				outcome = "player"
				if _opp_other_touch:
					reason = "out"
				elif _opp_opportunity_active:
					if _opp_press_count > 0:
						reason = _opp_press_reason if _opp_press_reason != "" else "late"
					else:
						reason = "miss" if _opp_in_range_seen else "far"
				else:
					reason = "miss" if _opp_in_range_seen else "far"
			else:
				outcome = "player"
				reason = "out"
		else:
			outcome = "system"

	if outcome == "serve_error":
		_serve_errors += 1
		_opp_opportunity_active = false
		_opp_perfect_touch = false
		_opp_spike_pending = false
		_toast("发球失误，重发", Color(0.8, 0.85, 1.0))
	elif outcome == "system":
		_system_errors += 1
		if OS.get_environment("CV_BT_DEBUG") == "1":
			print(TAG, " SYSTEM_RESEND last_team=", last_team_id, " lx=", lx, " on_player_side=", on_player_side, " in_court=", in_court, " ball=", ball.global_position, " was_service=", was_service, " atker=", (ball.atker.player_name if ball.atker != null else "null"), " hit=", ball.hit_times)
		if _opp_opportunity_active and not _opp_other_touch:
			_opportunities = maxi(0, _opportunities - 1)
		_opp_opportunity_active = false
		_opp_perfect_touch = false
		_opp_spike_pending = false
		_toast("陪练未续上，系统重发", Color(1.0, 0.8, 0.45))
	else:
		_misses += 1
		if _opp_opportunity_active:
			if _opp_other_touch:
				reason = "out"
			elif _opp_press_count > 0:
				reason = _opp_press_reason if _opp_press_reason != "" else "late"
			else:
				reason = "miss" if _opp_in_range_seen else "far"
			_opp_opportunity_active = false
		elif reason == "":
			reason = "out"
		_opp_perfect_touch = false
		if not _reasons.has(reason):
			_reasons[reason] = 0
		_reasons[reason] = int(_reasons[reason]) + 1
		_combo = 0
		_rounds_completed += 1
		_opp_spike_pending = false
		_toast("失误：" + str(REASON_LABELS.get(reason, reason)), Color(1.0, 0.55, 0.55))
		if _goal_type == "combo":
			_finish_session("combo_broken")
		elif _goal_type == "balls" and _rounds_completed >= _goal_value:
			_finish_session("goal")
	_refresh_hud()


# ============================ 辅助提示 ============================

func _update_hint(ball) -> void:
	if not is_instance_valid(_lbl_hint):
		return
	if not _hints:
		_lbl_hint.text = ""
		return
	if bool(ball.disable):
		_lbl_hint.text = "你来发球：松手抛球，再起跳平扣"
		return
	var t1_dir: float = float(_trainee.team_dir)
	var incoming_opp: bool = ball.belonging == _opp_team and ball.shooter != null \
		and ball.shooter.team == _opp_team and float(ball.hit_times) >= 3
	if incoming_opp:
		_hint_pred_counter += 1
		if _hint_pred_counter >= 6:
			_hint_pred_counter = 0
			_hint_pred_lx = NAN
			if _traj_script != null:
				var pred = _traj_script.predict_ball(ball)
				if pred is Dictionary and not pred.is_empty() and not bool(pred.get("hit_net", false)):
					var p_lx = pred.get("landing_x", NAN)
					if p_lx != null and not is_nan(float(p_lx)):
						_hint_pred_lx = float(p_lx)
		var lx: float = _hint_pred_lx if not is_nan(_hint_pred_lx) else float(ball.target_position.global_position.x)
		var zone := "中路"
		var trainee_x: float = float(_trainee.global_position.x)
		if absf(lx - trainee_x) < 110.0:
			zone = "追身"
		elif absf(lx) < 280.0:
			zone = "近网"
		elif absf(lx) < 560.0:
			zone = "中场"
		else:
			zone = "底线"
		var parry_state: Dictionary = _trainee_parry_state(ball)
		var parry_suffix := ""
		if bool(parry_state.get("forbidden", false)):
			parry_suffix = " ｜ 不可弹反（禁区内）"
		elif not bool(parry_state.get("parry_ball", false)):
			parry_suffix = " ｜ 不可弹反（球速需 > %d）" % int(parry_state.get("threshold", 2000.0))
		else:
			parry_suffix = " ｜ 可弹反"
		_lbl_hint.text = "来球 %d ｜ 落点：%s%s" % [int(ball.speed), zone, parry_suffix]
	elif ball.belonging == _trainee_team and not bool(ball.is_service):
		_hint_pred_counter = 0
		_lbl_hint.text = "弹反成功会把球慢慢弹回去；球留在己方时可直接扣或空摘"
	else:
		_hint_pred_counter = 0
		_lbl_hint.text = "站到落点下方，球进可扣范围时按平扣"


# ============================ HUD ============================

func _show_hud() -> void:
	_destroy_hud()
	var tree_root := get_tree().root
	_hud_layer = CanvasLayer.new()
	_hud_layer.name = "BT_HudLayer"
	_hud_layer.layer = 105
	tree_root.add_child(_hud_layer)
	_hud_root = Control.new()
	_hud_root.name = "BT_HudRoot"
	_hud_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hud_layer.add_child(_hud_root)
	_hud_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	_hud_panel = PanelContainer.new()
	_hud_panel.name = "BTPanel"
	_hud_panel.custom_minimum_size = Vector2(440, 0)
	_hud_panel.position = Vector2(16, 16)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.05, 0.07, 0.11, 0.82)
	style.border_color = Color(0.35, 0.78, 1.0, 0.35)
	style.set_border_width_all(1)
	style.set_corner_radius_all(8)
	style.content_margin_left = 14
	style.content_margin_right = 14
	style.content_margin_top = 10
	style.content_margin_bottom = 10
	_hud_panel.add_theme_stylebox_override("panel", style)
	_hud_root.add_child(_hud_panel)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 3)
	_hud_panel.add_child(vbox)

	var title := Label.new()
	title.text = "弹反训练"
	title.add_theme_font_size_override("font_size", 20)
	vbox.add_child(title)

	_lbl_goal = _hud_label(15, Color(0.75, 0.9, 1.0))
	vbox.add_child(_lbl_goal)
	_lbl_combo = _hud_label(17, Color(1.0, 0.95, 0.7))
	vbox.add_child(_lbl_combo)
	_lbl_parry = _hud_label(16, Color(0.85, 0.95, 0.85))
	vbox.add_child(_lbl_parry)
	_lbl_other = _hud_label(15, Color(0.8, 0.86, 0.92))
	vbox.add_child(_lbl_other)
	_lbl_reaction = _hud_label(15, Color(0.8, 0.86, 0.92))
	vbox.add_child(_lbl_reaction)
	_lbl_miss = _hud_label(15, Color(1.0, 0.8, 0.8))
	vbox.add_child(_lbl_miss)
	_lbl_extra = _hud_label(14, Color(0.7, 0.76, 0.86))
	vbox.add_child(_lbl_extra)
	_lbl_hint = _hud_label(14, Color(0.55, 0.9, 1.0))
	_lbl_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	vbox.add_child(_lbl_hint)

	var buttons := HBoxContainer.new()
	buttons.add_theme_constant_override("separation", 8)
	vbox.add_child(buttons)
	_btn_pause = _make_button("暂停", 96, _on_pause_pressed)
	_btn_pause.custom_minimum_size = Vector2(96, 36)
	_btn_pause.add_theme_font_size_override("font_size", 15)
	buttons.add_child(_btn_pause)
	var resend_btn := _make_button("重发本球", 104, _on_resend_pressed)
	resend_btn.custom_minimum_size = Vector2(104, 36)
	resend_btn.add_theme_font_size_override("font_size", 15)
	buttons.add_child(resend_btn)
	var end_btn := _make_button("结束训练", 104, _on_end_pressed)
	end_btn.custom_minimum_size = Vector2(104, 36)
	end_btn.add_theme_font_size_override("font_size", 15)
	buttons.add_child(end_btn)

	# toast
	_toast_wrap = CenterContainer.new()
	_toast_wrap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_toast_wrap.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_hud_root.add_child(_toast_wrap)
	_toast_label = Label.new()
	_toast_label.add_theme_font_size_override("font_size", 28)
	_toast_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	_toast_label.add_theme_constant_override("outline_size", 6)
	_toast_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_toast_label.visible = false
	_toast_wrap.add_child(_toast_label)


func _hud_label(font_size: int, color: Color) -> Label:
	var l := Label.new()
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", color)
	return l


func _destroy_hud() -> void:
	if is_instance_valid(_hud_layer):
		_hud_layer.queue_free()
	_hud_layer = null
	_hud_root = null
	_hud_panel = null
	_lbl_goal = null
	_lbl_combo = null
	_lbl_parry = null
	_lbl_other = null
	_lbl_reaction = null
	_lbl_miss = null
	_lbl_extra = null
	_lbl_hint = null
	_btn_pause = null
	_toast_wrap = null
	_toast_label = null
	if _toast_tween != null and _toast_tween.is_valid():
		_toast_tween.kill()
	_toast_tween = null


func _refresh_hud() -> void:
	if not is_instance_valid(_lbl_goal):
		return
	_lbl_goal.text = "目标：%s ｜ 难度：%s" % [_goal_text(), DIFF_LABELS[max(0, DIFF_KEYS.find(_difficulty))]]
	_lbl_combo.text = "当前连弹 %d ｜ 本组最高 %d ｜ 本地最佳 %d" % [_combo, _best_combo, int(_cfg.get("best_combo", 0))]
	var rate := "--"
	if _opportunities > 0:
		rate = "%d%%" % int(round(100.0 * float(_parries) / float(_opportunities)))
	_lbl_parry.text = "弹反成功 %d / 机会 %d（%s）" % [_parries, _opportunities, rate]
	_lbl_other.text = "其他接法：空摘 %d ｜ 保护 %d ｜ 完美拦网 %d ｜ 未弹反 %d" % [_other_digs, _protects, _perfect_blocks, maxi(0, _opportunities - _parries)]
	var avg := "--"
	if _reaction_count > 0:
		avg = "%d ms" % int(round(_reaction_total / float(_reaction_count)))
	_lbl_reaction.text = "平均反应：%s ｜ 完成回合 %d ｜ 用时 %.1f 秒" % [avg, _rounds_completed, _elapsed]
	_lbl_miss.text = "失误 %d：按早 %d · 按晚 %d · 没到位 %d · 没按 %d · 打飞 %d" % [
		_misses, int(_reasons.get("early", 0)), int(_reasons.get("late", 0)),
		int(_reasons.get("far", 0)), int(_reasons.get("miss", 0)), int(_reasons.get("out", 0))]
	_lbl_extra.text = "系统重发 %d ｜ 发球重发 %d" % [_system_errors, _serve_errors]


func _toast(text: String, color: Color = Color.WHITE) -> void:
	if not is_instance_valid(_toast_label):
		return
	_toast_label.text = text
	_toast_label.add_theme_color_override("font_color", color)
	_toast_label.modulate = Color(1, 1, 1, 1)
	_toast_label.visible = true
	if _toast_tween != null and _toast_tween.is_valid():
		_toast_tween.kill()
	_toast_tween = _toast_label.create_tween()
	_toast_tween.set_ignore_time_scale(true)
	_toast_tween.tween_interval(0.35)
	_toast_tween.tween_property(_toast_label, "modulate:a", 0.0, 0.55)
	_toast_tween.tween_callback(func(): if is_instance_valid(_toast_label): _toast_label.visible = false)


func _on_pause_pressed() -> void:
	if not _session_active or _session_finished:
		return
	_paused = not _paused
	Game.is_stop = _paused
	if is_instance_valid(_btn_pause):
		_btn_pause.text = "继续" if _paused else "暂停"
	_toast("已暂停" if _paused else "继续训练", Color(0.8, 0.9, 1.0))


func _on_resend_pressed() -> void:
	if not _session_active or _session_finished or _paused:
		return
	if _opp_opportunity_active and not _opp_other_touch:
		_opportunities = maxi(0, _opportunities - 1)
	_serve_phase_reset()
	_waiting_round_reset = false
	_round_ended_captured = false
	if _director != null:
		_director.reset_for_round()
	RoundManager.servicer = _trainee
	_toast("已重发本球", Color(0.8, 0.9, 1.0))


func _on_end_pressed() -> void:
	if not _session_active or _session_finished:
		return
	_finish_session("manual")


# ============================ 结算面板 ============================

func _show_summary(reason: String) -> void:
	_close_summary()
	if is_instance_valid(_hud_root):
		_hud_root.visible = false
	var tree_root := get_tree().root
	_summary_layer = CanvasLayer.new()
	_summary_layer.name = "BT_SummaryLayer"
	_summary_layer.layer = 110
	tree_root.add_child(_summary_layer)
	_summary_root = Control.new()
	_summary_root.mouse_filter = Control.MOUSE_FILTER_STOP
	_summary_layer.add_child(_summary_root)
	_summary_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.66)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	_summary_root.add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_summary_root.add_child(center)

	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(580, 0)
	panel.add_theme_stylebox_override("panel", _panel_style())
	center.add_child(panel)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 8)
	panel.add_child(vbox)

	var title := Label.new()
	title.text = "训练结束"
	title.add_theme_font_size_override("font_size", 26)
	vbox.add_child(title)

	var subtitle := Label.new()
	subtitle.add_theme_font_size_override("font_size", 18)
	subtitle.add_theme_color_override("font_color", Color(0.75, 0.92, 1.0))
	match reason:
		"goal":
			subtitle.text = "目标完成！"
		"combo_broken":
			subtitle.text = "连弹中断"
		_:
			subtitle.text = "训练结束（手动）"
	vbox.add_child(subtitle)

	var rate := "--"
	if _opportunities > 0:
		rate = "%d%%" % int(round(100.0 * float(_parries) / float(_opportunities)))
	var avg := "--"
	if _reaction_count > 0:
		avg = "%d ms" % int(round(_reaction_total / float(_reaction_count)))
	var lines := [
		"目标：%s ｜ 难度：%s ｜ 角色：%s" % [_goal_text(), DIFF_LABELS[max(0, DIFF_KEYS.find(_difficulty))], OWN_ROLE_LABELS[max(0, OWN_ROLE_KEYS.find(_own_role))]],
		"本组最高连弹：%d（本地最佳：%d）" % [_best_combo, int(_cfg.get("best_combo", 0))],
		"弹反成功：%d / 机会 %d（%s）" % [_parries, _opportunities, rate],
		"其他接法：空摘 %d ｜ 保护 %d ｜ 完美拦网 %d" % [_other_digs, _protects, _perfect_blocks],
		"平均反应：%s" % avg,
		"失误：%d 次 ｜ 按早 %d · 按晚 %d · 没到位 %d · 没按 %d · 打飞 %d" % [
			_misses, int(_reasons.get("early", 0)), int(_reasons.get("late", 0)),
			int(_reasons.get("far", 0)), int(_reasons.get("miss", 0)), int(_reasons.get("out", 0))],
		"完成回合：%d ｜ 用时：%.1f 秒" % [_rounds_completed, _elapsed],
		"系统重发：%d ｜ 发球重发：%d" % [_system_errors, _serve_errors],
	]
	for line in lines:
		var l := Label.new()
		l.text = line
		l.add_theme_font_size_override("font_size", 16)
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		vbox.add_child(l)

	var buttons := HBoxContainer.new()
	buttons.alignment = BoxContainer.ALIGNMENT_END
	buttons.add_theme_constant_override("separation", 12)
	vbox.add_child(buttons)
	var again_btn := _make_button("再来一组", 124, _on_summary_again)
	buttons.add_child(again_btn)
	var settings_btn := _make_button("修改设置", 124, _on_summary_settings)
	buttons.add_child(settings_btn)
	var home_btn := _make_button("返回首页", 124, _on_summary_home)
	buttons.add_child(home_btn)


func _close_summary() -> void:
	if is_instance_valid(_summary_layer):
		_summary_layer.queue_free()
	_summary_layer = null
	_summary_root = null


func _on_summary_again() -> void:
	if not _session_finished:
		return
	_close_summary()
	Game.is_stop = false
	_paused = false
	_reset_session_stats()
	_elapsed = 0.0
	_waiting_round_reset = false
	_round_ended_captured = false
	_serve_phase_reset()
	if _director != null:
		_director.reset_for_round()
		_director.active = true
	if is_instance_valid(_hud_root):
		_hud_root.visible = true
	if is_instance_valid(_btn_pause):
		_btn_pause.text = "暂停"
	RoundManager.servicer = _trainee
	_session_active = true
	_session_finished = false
	_refresh_hud()


func _on_summary_settings() -> void:
	_stop_training(true, true)


func _on_summary_home() -> void:
	_stop_training(true, false)
