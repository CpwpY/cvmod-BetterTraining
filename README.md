# 弹反训练（BetterTraining）

给《赛博排球》加一个可以反复练弹反的训练入口：每回合由你发球，陪练队真实接发、组织、扣球，你用平扣把高速来球弹回去，HUD 实时记录连弹、成功率、反应和失误原因。作者：CPY。适配版本：**0.73.1 / 0.73.2**（Steam 0.73.1 Windows headless + 恢复的 0.73.2 源 Godot 4.6 headless 隔离实测；不兼容/不验证旧版）。更新记录（CHANGELOG）即下方各版本更新节。

---

## 0.4.1 更新（2026-12-31，适配 0.73.1 / 0.73.2 弹反新规）

- **0.73.2 原生弹反规则**：`Player.PARRY_MIN_BALL_SPEED=2000`，`is_parry_ball()` 判定“对手击球且 `ball.speed > 2000`”；新增 `is_parry_forbidden()` / `Team.no_parry_zone_percent()`（`match_settings.no_parry_zone_percent`，-100..100，正数从网前、负数从底线算）。命中 `on_atk_enter`/`atk_add_force` 在禁区且本可为弹反球时提前 return，不发射 `on_atk_add_force`。0.73.1 及更早仍是旧规则 `ball.speed > 1500`、无禁区；0.73.1 的 MatchSettings 会**拒绝未知键**（实测 `apply_match_settings({"no_parry_zone_percent":40})` 返回失败且其他设置不变）。
- **运行时特性检测（不写死单一门槛）**：`BetterTraining.gd` 与 `TrainingDirector.gd` 新增 `_native_parry_min_speed()`（从实际 Player 脚本常量 `PARRY_MIN_BALL_SPEED` 探测，缺省旧版 1500）、`_native_parry_allowed(p,ball)`/`_trainee_parry_state`（有 `is_parry_ball` 时调用原生并检查 `is_parry_forbidden`；旧版回退“对手击球且 speed>1500”）。0.73.1 下 1800 来球按可弹反处理，0.73.2 下 1800 不按可弹反处理；两版都工作。
- **0.73.2 弹反禁区在 BT 中的处理**：
  - **训练策略**：`_training_match_policy_patch` 只在当前设置字典**确实存在** `no_parry_zone_percent`（0.73.2）且非0时强制为 **0**，并把用户原值记入 `_saved_match_overrides`；退出/外部离开时 `_restore_training_match_settings` 恢复原值。0.73.1 无此键时**绝不发送**该键，避免未知参数导致整个设置 patch 失败或污染已有设置。`match_count`/目标分等允许项仍按 0.4.0；场地/网高/球大小固定1.0、轮转关闭、后排≤1 不变。
  - **真实设置面板**：0.73.2 训练中 `MatchSettingPanel` 的 `no_parry_zone_spin` 置为只读、显示0、置灰、附 tooltip，状态栏限制提示追加“弹反禁区 0%”；0.73.1 没有该控件自动跳过。关闭/退出恢复控件可编辑与状态；API 强改 `no_parry_zone_percent=30` 被立即拉回0。
  - **提示/机会/判分**：`_update_hint` 对来球显示“可弹反”或“不可弹反（球速需 > N）”或“不可弹反（禁区内）”；`_update_opportunity` 仅对原生允许弹反的来球建立机会（0.73.1 门槛1500；0.73.2 门槛2000且不在禁区）。`_on_trainee_atk_force` 仍只认原生实际进入弹反分支产生的 `cur_atk_value=5000000`（不能在回调里复查球速：原生弹反分支已把 `ball.velocity` 清零），因此 0.73.2 的 1500–2000 普通击球与禁区内提前 return 均不会误计 `_parries`/`_combo`。
  - **导演/一触攻**：`TrainingDirector._do_receive` 的弹反分支由 `_native_parry_allowed(_receiver, ball)` 门控；禁区/未达门槛时不调用 `atk_rpc`、不设置 `_first_touch_kind="parry"`/`_we_attacked`/`_parry_cd_until`，改走正常一传 `first_touch`（若其它条件满足）。`_custom_spike_valid` 的拦网分支改按 `need_speed = _native_parry_min_speed()+50` 校验（0.73.2=2050，0.73.1=1550；原1900在0.73.2会误收1900–2000球），并在玩家当前处于禁区时拒绝把球路当作可弹反练习；`Trajectory.parry_window_ok(..., need_speed)` 由导演传入同一动态值（默认仍2050供独立调用）。
- **验证证据（两版隔离、无 SCRIPT ERROR/Parse Error）**：
  - **Steam 0.73.1**（真实 `game.exe --headless --fixed-fps 60`，D盘隔离 appdata）：`version=0.73.1`、检测门槛1500；原生 `atk_add_force` 边界 1499/1500 不弹反，1501/1999/2000/2001/2600 弹反；BT 1800 来球：机会1、提示“可弹反”，原生弹反后 `parries=1/combo=1`；3000 同样通过。导演探针 1800 走 `kind=parry`（旧0.4.0硬编码2000会跳过），1500 走一传，3000 走弹反。auto-bot 训练回归：12攻、first_touch12、set12、helper尝试9、回合2、misses2、sys0、parries1、最大球速7974、无脚本错误；退出AI5/5恢复。设置探针：新键写入被旧版拒绝且不改设置；训练中仅 patch court/backrow，无 no_parry 键；面板无新控件不报错；退出恢复 court1.25/backrow2并保留允许的 regular12/line60。
  - **恢复源 0.73.2 PC 副本**（Godot 4.6 headless，D盘隔离工程/用户目录）：`version=0.73.2`、检测门槛2000；原生边界1499/1500/1501/1999/2000均不弹反，2001/2600弹反；禁区+50近网(web≈50)不弹反且不发射信号、cur_atk_value保持-12345、球atker未变，+50底线(web≈820)可弹反；-50近网可弹反、-50底线不可弹反。BT 1800来球：机会0、提示“不可弹反（球速需 > 2000）”，原生普通击球后parries/combo仍0；3000来球：机会1、提示“可弹反”，弹反后parries1/combo1；强设禁区50（绕过策略直接改字段）3000来球：机会0、提示“不可弹反（禁区内）”，原生不发射信号、不误计。导演探针：1800不选弹反→一传；3000选 `parry`、无 first_touch；禁区50近网3000不选弹反→一传，无 `atk` 动画/信号。auto-bot 训练回归：8攻全部前排、first_touch8、set8、helper尝试4、回合3、misses3、sys0、最大球速8779、无脚本错误，退出AI5/5恢复。设置探针：预置 court1.25/backrow2/regular11/no_parry40 → 开训覆写 court1.0/backrow1/no_parry0、原值保存含 no_parry40；面板新控件只读显示0、状态栏含“弹反禁区 0%”；API强改 no_parry30立即回0；关闭面板控件恢复可编辑；退出恢复原值 court1.25/backrow2/no_parry40，训练中允许的 regular12/line60 保留。
  - **限制/未测**：未在真实 Steam 0.73.2（仅恢复源 PC 副本）或 Android 真机验证；未测真人手感/渲染/音频/25+2；0.73.2 Steam 主场景直接运行会卡 Steam 初始化（继承恢复工程限制），本轮用其 `tools` 场景+手动 BaseMap 驱动 BT 训练；测试中的原生边界/禁区/Director分支是直接调用原生 `atk_add_force` 与合成球位（不是完整真人按键对局），auto-bot 训练回归覆盖真实发球/接发/二传/扣球/helper链路；`atk_rpc` 在禁区的完整动画碰撞由原生源码同守卫+导演不发起调用共同保证，未做真人动作帧级验收。0.4.0 的后排/设置/Glow/锁限制继续沿用。

---

## 0.4.0 更新（2026-12-23，仅 0.73.0）

- **仅适配 0.73.0**：0.73.0 的 Train 可直接打开新“比赛设置”（MatchSettingPanel）；本版适配新后排/拦网/完美拦网规则并明确限制不支持项。0.72.10 及更早版本不再兼容测试；旧版回退不再作为承诺（源码保留的防御式能力判断不改变本口径）。
- **后排起跳不能扣**：0.73 用 `team.back_row_size()/is_back_row()/can_player_block()` 判定；BT 训练队 1 把真人放在首位（前排），训练队 2 只让 `can_block_by_rule()` 的前排球员担任网口攻手。`_pick_attacker_scored`、`_choose_quick_attacker`、`_choose_ft_attacker`、`_choose_attacker`、`_assign_others_back_row`、`_ensure_back_row_roles` 及 `_do_attack`/二传二触/`_begin_first_touch_attack`/`_serve_tick` 的 `atk_rpc` 均经前排校验；没有可用前排时不出手，不调用会被规则拒绝的 `atk_rpc`。
- **后排拦网犯规 / `is_block` / `is_block_pose`**：0.73 的 `is_block = can_block_by_rule() && is_block_pose`（后排恒 false，且 `Ball.on_collide` 对后排 pose 碰高球判犯规）。BT 的拦网手 `_pick_blocker` 只选 `can_block_by_rule()` 前排；`_opponent_blockers`/`_trainee_blocking` 以 `is_block` 为准，不再把仅 pose 当有效拦网；后排球员（含 helper）移动目标限制在距网 ≥110px 的安全区，避免贴网 pose 被吹后排犯规。`back_row_line_percent` 0–100 均保留并生效；`back_row_count` 训练中限制为 **0–1**（3 人训练至少保留 2 名前排；更高值自动限为 1）。
- **完美拦网 0.15s 锁与 Glow**：0.73 把 `PERFECT_BLOCK_DIG_LOCK_TIME` 从 0.6s 改为 **0.15s**、默认 `Glow` 描边改为 `defend.modulate=2.6→白`（0.5s 保持+0.25s 淡回，`perfect_outline` 恒 false）。BT 的 `_dig_locked` 继续动态调用 `ball.is_perfect_block_dig_locked()`，helper/Director/`_serve_tick` 锁守卫原样生效；BT 不改 `defend.modulate`/描边，HUD 仍只按信号把同帧“保护”转为独立“完美拦网”、不计弹反/不双计，0.3.8 的“成功后保留当前连弹（不清零、不 +1）”继续生效。
- **AI 炼狱完美拦网**：0.73 新增 `ActionNode.can_perfect_block`/`_try_perfect_block_ai()`/`Player.can_open_perfect_block_ai()`（`difficult==Apocalypse && state==AI`）。BT 训练期间仍关闭陪练与 helper 的 `ActionNode.ai_enabled`（实测 5/5 关闭，退出恢复），BT 不调用 `request_perfect_block_ai()`；因此原生 AI 完美拦网不会在 BT 训练中插手，也没有把它新增为陪练主动技能（需另立玩法确认）。退出后原版 AI 按其 0.73 规则恢复。
- **0.73 新比赛设置兼容/限制**（`BetterTraining` 监听 `Game.match_settings_changed` 并约束）：
  - **固定 1.0**：`court_size_factor`、`net_height_factor`、`ball_size_factor`（`Trajectory.gd` 物理/落点/Solver 与站位按默认几何标定，不尝试适配可变场地/网高/球大小）。
  - **强制关闭**：`serve_rotation=false`（本训练固定每回合由你发球；轮转换发球人会破坏流程）。
  - **允许并生效**：`back_row_line_percent` 0–100、`back_row_count` 0–1；`match_count`/`regular_set_score`/`final_set_score` 可改，但训练中 `RoundManager.can_score_change=false` 且按 BT 自身目标（无限/连弹/回合/时长）结算，不加分、不触发比赛结束，仅保留数值。
  - **真实设置面板**：训练中打开游戏 `MatchSettingPanel` 时，场地/网高/球大小与后排人数控件置灰只读、发球轮转禁用、后排人数上限=1，并在状态栏显示“弹反训练限制…”；通过 API 强改不支持值时自动拉回并 toast。进入训练前保存被覆盖的原值，退出/外部离开时恢复（训练中允许改的后排线/分数/可支持值保留）；面板关闭/离开训练后恢复控件可编辑与原始上限 6。
- **0.73 其它接口/本地化**：`Player.dash()` 现返回 `BaseForce`、`jump()->bool`、`atk_rpc/atk_angle` 新增可选 `ignore_back_row_rule`（BT 保持默认不绕过规则）；BT 的 `p.dash()` 调用忽略返回值、不依赖 `ActionNode.dash_jump`。`SettingButton`/新设置面板/结算/回首页路径与 BT 自有中文 UI/`user://BetterTraining.json` 在 0.73 实测正常；`ModLoader`/`ModMarket` 加载逻辑未变。
- **Steam 0.73.0 实测（2026-12-23，`game.exe --headless --fixed-fps 60`，D 盘专属隔离 appdata；仅 Windows headless，不是手机/真人手感）**：
  - **默认设置 24 攻回归**（`_bt0730_features.py`）：attacks24、first_touch25、set25、helper 尝试18、完成回合5、misses5、sys1、serve_err4、无 `SCRIPT ERROR`；攻击触点中位 above104.4px、最大球速8223；退出清理 active/director=false、5/5 AI 恢复。
  - **后排规则标准阵容**（`_bt0730_backrow*.py`，`back_row_count=1, line=50`）：team1 trainee Main 为前排(idx1/rank0)、helpers 后排；team2 仅前排 Sub 为攻手（Main rank2 后排不扣/不拦）。24 次进攻全部 `front=true`：attacks24、first_touch24、sets24、helper 尝试17、完成6回合、misses6、sys0、serve_err7、无 `SCRIPT ERROR`；reasons 仅 far6（无打飞/后排犯规）。`line=100` 再跑 8 攻全部前排、sys0。own_role=Sub 的入口/开训烟测正常（该自动脚本按 Main 习惯发球，未作为 Sub 全程实测）。
  - **设置策略/真实面板**（`_bt0730_settings_guard.py`）：预置 court1.25/net1.2/ball1.15/rotation=true/backrow2/line50 + match_count3/11/7；开训自动限为 court1.0/net1.0/ball1.0/rotation=false/backrow1，分数保留。真实 `GameCanvs._on_menu_button_pressed()` 打开的面板中场地/网高/球大小 `editable=false`、rotation `disabled=true`、后排 `editable=false/max=1`、状态栏限制提示、line/分数仍可编辑；API 强改 1.4/1.3/1.2/rotation true/backrow2 立即拉回1.0/1.0/1.0/false/1（允许的line65/分数12/8保留）；允许改 line75/backrow1/count5/分数21/11 后保持；关闭面板 `is_stop/in_setting` 复位、控件恢复可编辑/上限6；外部退出后原值 1.25/1.2/1.15/rotation true/backrow2 恢复，训练中改的 line75/5/21/11 保留。
  - **完美拦网/Glow/0.15s 锁**（`_bt0730_glow.py`、`_bt0730_glow_backrow.py`、`_bt0730_lock_guard.py`、`_bt0730_hud_native.py`）：真实 `Jump1`+碰撞触发原生完美拦网；默认 Glow=true，`defend.modulate` 由白→`(2.6,2.6,2.6)`→约0.75s后回白，`perfect_outline=false`，BT 未改该视觉；球锁连续 `is_perfect_block_dig_locked()=true` 后约10个物理帧（0.15–0.17s）解除。锁内 helper 不发起 dig，清锁同帧 `SecondAtker` 成功 dig；HUD 单列“完美拦网1”、`parries=0`、`protects=0`，combo2 在成功后及回球后保持2；back_row_count=1 时 trainee 在前排仍可原生完美拦网。
  - **0.73 核心生命周期/连弹策略/回归**（`_bt0730_combo_policy.py`、`_bt0730_ui_exit.py`、`_bt0730_lock_guard.py`）：普通保护/空摘仍清零连弹、平扣弹反仍 +1、无触球回半场仍清零；home 按钮 index4 在 back(5) 前、设置选副攻开训成功并写配置、结算/再来一组统计归零、退出 `ai_enabled=6/6、state=AI 5/6、HUD/设置/结算层释放、can_score/static_team/skip_fall_delay/game_mod` 恢复；`_serve_tick` 属默认关 BT_SERVE 分支，仅静态核对。
- **未测/已知限制**：仅 Steam 0.73.0 Windows headless；未测 Android 真机/触控/渲染/音频、真人连续弹反手感、25+2 对炼狱；旧 AI 主攻参与/二传自打/副攻失配/一触重排未改。**实验阵容（双主攻/全主攻）+ 后排规则**：标准阵容表现正常；双主攻/全主攻在后排1下未出现非法后排攻/脚本错误，但进攻转化明显偏低、系统重发多（实验阵容原有高球节奏问题被放大），本轮未调校，建议用标准阵容。`_serve_tick` 默认关未启用实测。上述限制为交付边界，默认设置（后排0、各因子1.0、无轮转、标准阵容）回归正常。

---

## 0.3.8 更新（2026-12-22）

- **用户拍板：完美拦网后继续连弹**：
  - 成功前当前连弹为 N（含 N≥1）时，完美拦网成功后 **连弹保持 N，不清零、不 +1**；下一次平扣弹反成功仍按原规则 +1。完美拦网仍是防守成功：**不计入“弹反成功”/弹反成功率、不计普通保护、不双计**；HUD/结算仍单列“完美拦网 N”（`空摘 / 保护 / 完美拦网 / 未弹反`）。
  - 实现：新增 `_opp_perfect_touch` 机会内标记；`_on_trainee_defended` 先暂记并为新的防守触球清标记，`_on_trainee_perfect_block(true)` 在同帧把暂记保护转为独立“完美拦网”并置位标记；`_update_opportunity` 在完美拦网把球送回陪练半场时**保留 combo**、正常结束本拍机会（不再走“未弹反，连弹中断”分支）。普通保护（非完美 `on_defended`）/空摘或其他接法（`on_player_dig`）仍按旧规则在回球时清零 combo；平扣弹反 `_on_parry_success` 仍 +1；无触球回半场仍清零；完美拦网后若球落己方半场/按回合失误处理，仍沿用普通失误清零规则（不改变旧失误逻辑）。
  - 边界处理：新触球（普通防守/空摘）、新对手进攻、平扣弹反成功、回合结算、重发/重置/等待下一发球时清 `_opp_perfect_touch`（或 `_serve_phase_reset`/`_reset_session_stats` 全清），避免旧标记影响后续机会。0.3.7 的 0.6s dig 锁守卫（helper/Director/`_serve_tick`）、入口/设置/结算/退出清理、`has_method`/`has_signal` 旧版回退全部保留，未改 `Trajectory.gd`/`TrainingDirector.gd`/`cover.png`。
- **0.72.10 隔离 headless 实测（Steam 0.72.10，D 盘专属 appdata，均为脚本/信号级真运行、非真机手感）**：
  - 新增 `_bt07210_combo_policy.py`：真实 `Jump1` 输入+对手球碰撞触发原生完美拦网；成功后 `combo 2→2`、`best=2`、`parries=0`、`perfect_blocks=1`、`protects=0`，HUD 显示“完美拦网 1”；回球到陪练半场后 `combo=2`、`opp_active=false`、`other_touch=false`、`perfect_touch=false`，未清零；随后平扣弹反成功 `combo 2→3、best=3、parries=1`。普通保护仍 `combo 3→0、protects=1、perfect 仍1`；空摘/其他接法仍 `combo 2→0、other_digs=1、perfect 仍1`；无触球回半场仍 `combo 1→0`。
  - 回归重跑：`_bt07210_features.py` 24 攻（24 attacks、first_touch 25、set 25、helper 尝试 20、完成回合 3、misses 3、sys 1、serve_err 4、无 `SCRIPT ERROR`）；`_bt07210_lock_guard.py`（原生完美拦网锁内 helper 不 dig、清锁同帧成功起球、锁 36 帧）；`_bt07210_director_guard.py`（`_do_receive`/`_do_set` 锁内不发 touch、清锁同帧发 first_touch/set）；`_bt07210_ui_exit.py`（入口/设置/暂停/结算/再来一组/退出清理）全部通过。打包后 zip 解包到 `_bt07210_lab/zip_unpacked_038` 在 0.72.10 加载/开训成功，0.69.4 headless 旧版烟测也加载/开训成功（无新信号/方法时自动回退）。
  - 限制同 0.3.7：仅 Steam 0.72.10 Windows headless；未测手机触控/渲染/听感/真人连续弹反或对炼狱 25+2；旧 AI 问题（主攻参与、二传二触、副攻失配、一触重排）不在本轮。完美拦网保留连弹但不计入弹反成功数/不加连弹数，若要改为 +1 或并入其他统计需另行确认。

---

## 0.3.7 更新（2026-12-22）

- **适配 0.72.10（Steam 0.72.10，D 盘隔离 appdata headless 实测）**：
  - **完美拦网后的 0.6s 垫球锁守卫**：0.72.10 中完美拦网成功会让球 0.6 秒内不能被垫（`ball.is_perfect_block_dig_locked()`；`dig()/dig_rpc()/async_dig()` 锁内静默返回）。`BetterTraining._tick_helpers`（helper 接一传尝试前）、`_helper_rescue_dig`、`TrainingDirector._do_receive` 的第一触门、`_do_set` 的第二触门、`_serve_tick` 的抛球垫球前均先检查该锁；旧版无此方法时自动跳过检查。锁内只继续选位/等待，不发起被游戏吞掉的 `dig_rpc`，不绕过游戏的锁、不改 `dig_rpc` 也不改游戏数值。
  - **完美拦网 HUD 口径**：0.72.10 的完美拦网是“防守成功”（空中保持防御再按 Jump 开 0.25s 窗，旧竖直 dash 不再开窗），不会产生攻球 `cur_atk_value=5000000`，因此**不计入“弹反成功”**。同一次碰撞 `on_defended` 先到、`on_perfect_block_result(true)` 后到：在 `on_defended` 暂记的“保护”按同一物理帧转为独立的 **完美拦网** 计数，只计 1 次、不与攻球弹反或普通保护双计；HUD 与结算显示“完美拦网 N”（`空摘 / 保护 / 完美拦网 / 未弹反`）。它仍算“其他接法”，不续连弹、保持既有“非平扣弹反不延续连弹”行为；若希望完美拦网续连弹或并入其他统计，属产品口径，待确认。
  - **旧版回退**：仅当玩家有 `on_perfect_block_result` 信号、球有 `is_perfect_block_dig_locked()` 方法时才启用新逻辑；0.69.4 / 旧版无该方法时保持原计数与发垫球路径（HUD 仅多一个恒为 0 的“完美拦网”项；0.69.4 headless 烟测可加载并开始训练，0.72.10 之外版本本轮未逐个重跑）。
- **0.72.10 实测记录（均 Steam 0.72.10、`--headless --fixed-fps 60`、独立 D 盘 appdata；非真机触控/听感结论）**：
  - 入口/设置/启动：首页“弹反训练”按钮生成并排在“To开始游戏”前；点按打开设置，选择我方=副攻后“开始训练”成功（`level_state=Train`、6 人、`cur_player=SubAtker`、配置写入 `user://BetterTraining.json`）；HUD/设置/结算挂根节点 CanvasLayer，不受 0.72.10 的 GameCanvs 面板清理影响。
  - 训练主循环（自动脚本，非真人）：24 次陪练进攻（Sub 23 / Main 1），first_touch 24、set 24、helper 接一传尝试 19、完成回合 4、`sys=0`、`serve_err=4`；攻击触点球在身体上方中位约 104px；无 `SCRIPT ERROR`。退出清理后 `_session_active=false`、director 停、5 名 AI 队员恢复 `ai_enabled=true`、全局计分/发球模式恢复；本轮未调 AI 强度，helper 性能仅保留诊断日志（未做性能验收）。
  - 完美拦网原生实测：真人位用真实 `Jump1` 输入 + 来球碰撞触发 0.72.10 原生完美拦网；信号顺序 `on_perfect_block_window(true)→(false)→on_defended→on_perfect_block_result(true)`；BT 计数 `保护 1→0、完美拦网=1、弹反成功=0、连弹不增加`，HUD 显示“完美拦网 1”；球锁持续 36 个物理帧（0.6s）后自动解除。随后球回到陪练半场时，既有“其他接法”路径按预期结束本次连弹（组合从 2 归 0），完美拦网仍只计 1 次。
  - 锁守卫 A/B：原生完美拦网锁内，同一组 helper 发垫球条件在锁内调用 `_tick_helpers` 不更新尝试帧/不发起 dig，清除锁后同帧同条件成功起球（`helper.is_dig_cd=true`、`ball.state=Dig`）；`TrainingDirector` 锁内 `_do_receive` 不发 `first_touch`（`touch_issued=[]`、first-touch 计数仍 0），清锁后同帧发 `first_touch` 并成功垫起；`_do_set` 锁内不触发 `set`，清锁后触发 `set` 并成功起球。
  - 退出/异常：暂停/继续、结算/再来一组（统计归零）、完全退出清理均通过；`_serve_tick` 的锁守卫只随默认关闭的 `BT_SERVE` 实验路径，本轮静态核对、未启用实测。
  - 限制：只在 **Steam 0.72.10 Windows headless** 隔离实测；未验证手机触控/渲染/音频、未在 0.72.10 重打对炼狱 25+2 或验证真实玩家连续弹反手感；0.3.5 README 所列主攻参与/二传二触/副攻失配/一触优先等旧问题不在本轮范围；0.72.10 按原生完美拦网口径未计攻球弹反，产品如另有要求以确认后的口径为准。

---

## 0.3.6 更新（2026-12-18）

- **0.70.4 兼容检查发布**：无代码改动。对照 `v0.70.4` APK 恢复源码（`apk-lift/cybervolley0704`）检查：本 mod 用到的 `ModLoader`/`ModMarket`/`Player`/`ActionNode`/`RoundManager`/`ReplayRecorder`/`ReplayPlayer`/`Game.start_game("Train")`/`Game.cur_player`/`is_in_room` 等均保留；0.70.4 改动集中在手机列表滚动/设置行鼠标过滤、房间/继续局/房主逻辑、身份文件路径和专用服务器 stdin，不影响单机 Train 弹反训练。
- 0.70.4 只做静态兼容检查（本机只有 Android APK 与 0.69.4 headless，无 0.70.4 真机/Windows 运行端）；0.69.4 headless 既有训练测试未重跑（代码未改）。

---

## 0.3.5 更新（2026-12-18）

- **训练录像可保存（配合 BetterReplay 0.2.1）**：不再在退出训练时调用 `Game.begin_replay_session()`（之前会把训练录像当回放会话丢弃）；BR 现在会把训练录像保存为 `replay_train_YYYYMMDD_HHMMSS.bin`，标题写“训练录像｜弹反训练（BetterTraining）｜时间”，与对局 `replay_...` 区分；BR 列表/导出/收藏都包含训练录像。
- **起跳/挥臂再收紧**：普通三触仍需球高于身体 ≥330px 才跳；二触快攻/二传二触窗口单独调整（球高于身体 40–220px、dx≤60、最低球高 web+110），避免低点挥臂；训练默认回归后 24 次进攻（Sub 22 / Main 2）、sys 1，不再出现 above>115/低点挥臂。
- **主攻/二传二触进攻仍是实验**：`BT_MAIN_ATK=1`（Sub 守深区接发、Main 第三触）训练中 Main 能打 15/17 次，但 setter→Main 的第三触失配很多（sys 27）；`BT_SETTER_ATK>0` 的二传二触（直接 atk_rpc 或快攻通道）也出现挥空/落球（sys 20+）。两者默认都关闭（`BT_MAIN_ATK=0`、`BT_SETTER_ATK=0`），**这三个问题（主攻参与、二传二触、副攻失配）还没有可靠修好**，默认继续用 Sub 主攻的稳定接发分配（official62/63 3-2）。
- **兼容性**：0.70–0.70.2；0.70.2 仅静态检查。

---

## 0.3.4 更新（2026-12-18）

- **修“扣球对不上点”**：普通三触起跳从“球高于身体 35px 就跳”改为**等球升到接近击球点（球高于身体 ≥330px）再跳**，避免球还在低位上升时弱跳/落地/二次跳、最后在低点挥臂；低平球（`low_peak`）也不再跳过挥臂窗口，统一要求球在身体上方 30–115px、水平差 ≤55px 再按。
  - 训练实测（24 次进攻）：攻击触点 `attack_y` 中位 −365、球在身体上方中位 113px、**无一次 above>115**；`attack fallback=0`、sys=0；之前低平球会在 body −139 / ball −299（above 160）时挥臂的问题不再出现。
- **训练不再关闭探头/补扣**：0.3.3 代码里第一触攻击（slow_over/rebound）已经和对抗一样在训练里开启；0.3.3 的 README 还写着“训练里关闭、match-only”，是旧文案，**已修正**。现在训练/对抗真正共用 `_ft_attack_enabled` 这段代码，没有 `match_mode` 门。
  - 说明：训练 headless 测试里 `first-touch attack begin` 为 0，是因为 trainee 不动、0 次弹反，场上没有形成“慢高球过网”或“我方攻球被拦回”的触发条件，不是被开关关掉；真人弹反回来的慢高球/被拦回的球在训练里也会用同一套探头/补扣逻辑。
- **兼容性**：0.70–0.70.2；0.70.2 仅静态检查。

---

## 0.3.3 更新（2026-12-18）

- **训练与对抗的陪练 AI 统一**：`TrainingDirector` 去掉训练专用分支，接发/攻手选择、二触快攻概率、扣球计划（`_compute_attack_plan`）、满力角度搜索、探头/补扣、弹反、保护者提前起跳、拦网/保护站位、二传 0.6s 反应门控都和对抗用同一套代码；训练难度不再降低陪练的扣球速度/线路（只保留对手发球仍在对抗模式）。
- **己方人机地面接一传**：训练里己方两名 helper 会预测陪练来球落点；落点在真人 200px 防守区之外时，最近的 helper 跑到落点、在地面（不跳）用 `dig_rpc` 把球接回对方后场，延续回合；落点在真人附近留给真人弹反/接球；真人刚触球后的原救援逻辑保留。
- **如实说明的训练现象**：陪练现在按对抗逻辑打“离三名防守人最远的空档”，己方 helper 会接走大部分球；headless 24 次进攻测试里 helper 地面一传 17 次、陪练扣球 24 次（attack_y −366.6、出球中位 7804.8）、sys=2、serve_err=6、parries=0（trainee 不动所以没球可弹）；真人走到空档/网口才有球可弹反。helper 的“一传”是地面 dig 回对方后场，不是传给二传组织；想做己方组织需再加二传/攻手 AI。
- **主攻参与度/探头**：默认仍保留 official62/63 3-2 的接发分配（Main 守深区，第三触 Main 约 5–9%）；`BT_MAIN_ATK=1` 可让 Main 第三触升到 17–31%，但 official64/65 两场 0-3，默认关闭。对抗里探头/补扣仍开（official63 T2 第一触自定义攻击 45 次）；训练与对抗一致也开（0.3.3 代码已取消 match-only，旧文案已改）。slow_over 条件：h 330–480、|ball.x|≤180、攻手离预计触点≤150px（优先非接应/非二传）。
- **兼容性**：0.70–0.70.2；0.70.2 仅做静态检查（无 0.70.2 真机/Windows 运行端）。

---

## 0.3.2 更新（2026-12-18）

- **副攻钉地板 / 冲刺扣**：修 `high_contact` 反判；高球 + 0–1 人拦网才加近网 Kill 候选（200/320），2 人拦网默认打深区平扣；默认不再用空中 `up_dash`，保留 `can_dash` 给扣球前一刻 `dash(team_dir)`（冲刺扣，提高出球速度/`final_spike_force`）；训练 `spike dash` 24 次、出球中位 3995→4647。
- **弹反（近网 press 版）**：快球进入近网接应的拍击区（h 70–260、|接应 x|≤280、|球 x|≤300、speed≥2000）时直接 `atk_rpc(NORMAL)`，走游戏原生 parry 分支把球弹起留本方；不再提前跳/定时赌时机，也不做低胜率的“弹反过网”。
- **补扣 / 慢球直攻 / 探头**：拦回球（`_opp_blocked_us`）h≥80、|x|≤260、触球速度≤1000、接应距球≤150 时可直接补扣；对手慢高球（speed<1500、h 280–480、到网口/本方侧）时第一触直接攻（探头）；高速拦回球不硬补，走空中 dig/张臂。
- **保护者提前起跳 + 拦回球空中接应**：攻手起跳时，非攻手保护者（side×120）同步起跳 + 二段跳，提前在空中等拦回球；接应若在拦回球附近（≤160px、h 80–420）也会起跳去够空中球；拦网后高速回球不再只靠地面等。
- **公平反应门控**：默认 `BT_REACTION=0.6`（二触/二传、挥臂、match 接发）；第一触/拦网/弹反不等反应（对齐原版 Apocalypse 的实际实现）。
- **对抗测试（如实说明）**：本地 25+2、0.69.4 headless 对原版炼狱；0.3.2 默认配置下 official55 **BT 3-0**（25-22、25-15、25-24；T2 74/T1 61）、official62 **BT 3-2**（T2 113/T1 117）、official63 **BT 3-2**（T2 112/T1 114）；也有 official56 **2-3**（T2 111/T1 121）、official60/61 等试验配置输球。**不是稳定全胜，方差仍大**；整场 3-2/3-0 已能在默认配置复现。
- **兼容 0.70.2**：已对照 `v0.70.2` APK 源码做静态检查——ModLoader/ModMarket 的 mod 加载与更新流程兼容、config 字段不变、ReplayRecorder/ReplayPlayer/ActionNode/RoundManager 未破坏性改动；`Game.is_room_host→is_authority` 等改动本 mod 未依赖。0.70.2 的 Ball 子步进/`is_reaction_over` 初始值/低球 Kill 瞄准有变化，未在 0.70.2 真机运行验证（本机只有 Android APK 与 0.69.4 headless）。
- **兼容性**：只做单机 Train 的弹反训练；0.70–0.70.2；0.69.4 仅开发期本地测试。

---

## 0.3.1 更新（2026-12-17，修复“断链”和“无二触攻”）

- **修断链（一触→二传、二传→扣球）**：
  - 一触失败增加重试（退回普通目标；再试“球靠本方 110px、低弧 330/160”），低球/近网/拦回球不再直接掉地；二传失败增加低弧重试（480/220）。
  - 三触站位从“落点/固定插值”改为**球下落到 -480 高度时的 x**（`_contact_x_for`）；攻手先跑到该点再起跳，挥臂窗口收紧为“球在人身前 ≤55px、高于身体 30–115px”，避免在检查圈边缘挥空。
  - 修了 `ball.atker` 触球后回位导致站位一直漂移的 bug（改用触球瞬间记录的 `_last_touch_x`）；拦回低球（峰值 <430 或球低于 120）不再强行二触攻，改为正常二传。
- **修“无二触攻”**：
  - 训练模式二触攻概率从 18%/30% 提高到 **50%/60%**（弹反/防守起球后），接发后也允许 **28%/35%** 直接二触攻；二触攻手不再因“同时是二传”被取消。
  - 训练复测（24 次进攻）：**15 次三触 + 9 次二触攻**；`system resend=0`、一触/二传 solver failed=0（`bt_features_fix14`）。
- **对抗测试（如实说明）**：累计 40+ 场 25+2；**尚未整场战胜炼狱**，但已能赢下单局：official39 第3局 25-21、official40 第1局 25-19、replay1 第2局 25-20、win1 第1局 25-20 + 第4局 25-17（局分 2-3，T2 104–110）、setrec2 第1局 25-15 + 第2局 25-22。最接近的整场：official40 T2 75（T1 79，1-2 后被 60 分钟上限打断）、replay1 T2 75（T1 76，1-2 后 6-6）、win1 2-3（T2 104）。
- **兼容性**：仍只做单机 Train 的弹反训练；0.70 及以上。0.69.4 仅开发期本地测试。

---

## 0.3.0 更新（2026-12-17）

- **陪练 AI 强化**：接发不再强制二传手接发、接发只在地面处理；二触可选快攻/拦回球直接进攻；扣球改为满力多线路（深区/近网角度族 + 空档 + 最深角）；拦网手贴网并只在二传触球/近网时起跳；传球/扣球失败改安全高球兜底，不再把球直接攻过网；深位二传时攻手会站到“上一触者→落点”中段；helper 预测缓存/节流，单帧约 8–11 µs（开发机实测）。
- **对抗测试（如实说明）**：本地用官方 25+2 五局三胜规则对原版炼狱（Apocalypse）打了 33 场完整对局，陪练队全部 0-3；单场最高 50 分（25-19、25-21、25-10），多数场次 30–46 分。0.3.0 提升的是陪练连续性与扣球/拦网质量，**尚未战胜炼狱**；弹反判定、弹反力度和数值没有改动。
- **兼容性**：仍只做单机 Train 的弹反训练；0.70 及以上。0.69.4 仅开发期本地测试。

---

## 功能一览

- **首页训练入口**：首页「开始游戏 → 训练」里新增「弹反训练」；原来的发球、主攻、副攻、二传训练保持不变。
- **真实发球起手**：每回合由你发球；对手 100% 用真实动作接发，再由二传组织、攻手起跳冲刺真扣，不用假喂球，也不改球路数值。
- **陪练有组织地续球**：对手三人由陪练导演统一调度（真实移动、冲刺、起跳、空摘、保护、扣球），接发 / 一传 / 二传 / 扣球分工明确；你弹反后，陪练按球况接起再组织，让你一回合里连续弹反。二传会起跳在空中传球（跳传），攻手会起跳后用空中上冲（二段跳）够高球、触球后下冲落地；无球权时站在地面的陪练会张开双臂（`is_defend`）保护接球。
- **队友不抢球、会补位**：我方另外两名队友不开原版 AI，不会抢你的来球；当你刚触过球（例如弹反后球留在你半场、按规则不能立刻再碰）时，队友会帮你空摘把球送过网，让回合继续。
- **目标**：无限连弹 / 连弹 N 次 / 固定球数（回合）/ 固定时长。
- **难度**：入门 / 标准 / 高压。入门来球更靠站位、节奏更慢、不主动钉地板；高压更多钉地板、线路更开。
- **落点偏好**：随机 / 追身 / 深区（底线）/ 中场 / 近网。
- **我方角色**：主攻 / 副攻 / 二传。
- **陪练阵容**：标准（二传·副攻·主攻）/ 双主攻 / 双副攻 / 全主攻。
- **辅助提示**：可开关的落点与来球速度提示。
- **实时 HUD**：当前连弹 / 本组最高 / 本地最佳、弹反成功 / 机会与成功率、其他接法（空摘 / 保护 / 完美拦网）、平均反应、完成回合与用时、失误原因分布（按早 / 按晚 / 没到位 / 没按 / 打飞）、系统重发 / 发球重发计数；按钮有暂停、重发本球、结束训练。
- **结算页**：本组最高连弹、成功率、失误分布、平均反应、完成回合和用时；可以再来一组、修改设置或返回首页。
- **配置与清理**：设置和本地最佳连弹保存在 `user://BetterTraining.json`；在 Mod 设置里卸载这个 Mod 时会自动删除该文件。

---

## 怎么用

1. 在「设置 → Mod」里安装或启用 `BetterTraining`。首页「开始游戏 → 训练」里会多出 **弹反训练**。
2. 点它进入设置，选好角色、陪练阵容、目标、难度、落点偏好和提示后点 **开始训练**。
3. **发球**：你是发球人，站在底线外。先按一次 **垫高 / 传球类按键**（如 AtkDig / DefendDig / PassBall / DropBall）松手抛球，再跳起按 **平扣或钉地板** 把球发出去，和游戏原本的发球操作一样。
4. 之后陪练接发 → 二传 → 攻手真扣。来球进入可扣范围前一点按 **平扣** 就是弹反；按早、按晚、没走到位都会在 HUD 的失误里分开统计。
5. 弹反成功打出去的是慢高球：可能过网，也可能留在你的半场。留在己方时按规则你刚触过球不能马上再碰，队友会补位空摘送过网；如果球最终落在你半场且没接起，按回合失误计，连弹中断。
6. 发球下网或出界会快速重发，不计失误；陪练系统没续上（陪练侧漏接或出界）会系统重发，不扣连弹。

### 设置项

- **我方角色**：你操作的队员；队友自动补位，不抢球。
- **陪练阵容**：对方三人配置；默认二传、副攻、主攻。
- **目标**：无限连弹 / 连弹 N 次（达到 N 结束；中途失误结束本组）/ 固定球数（完成 N 个回合）/ 固定时长。
- **难度**：入门 / 标准 / 高压。
- **落点偏好**：随机 / 追身 / 深区 / 中场 / 近网。
- **辅助提示**：显示预测落点区域与当前来球速度。

---

## 判定与实现说明

- **弹反判定完全走游戏原生逻辑**：平扣命中时按当前版本原生规则——0.73.1 及更早为球 `shooter` 是对方且 `ball.speed > 1500`；0.73.2 提高为 `ball.speed > 2000` 且在 `no_parry_zone_percent` 禁区内提前返回——才会触发游戏原本的弹反（力度 `5000000`、方向 `(team_dir, -2)`）。BT 通过 `is_parry_ball/is_parry_forbidden` 或旧版 `>1500` 运行时探测同步提示、机会与导演出手，不替代判定、不改弹反数值；训练策略在 0.73.2 自动把禁区固定0并在退出恢复原值。训练会话期间会持续把 `Game.time_scale` 拉回 1.0，屏蔽 AI 传球或弹反时触发的慢动作（暂停和结算不受影响；在极少数非训练/绕过策略场景仍以原生禁区为准）。
- **完美拦网（0.73 原生防守技）≠ 攻球弹反**：0.73 仍是空中防御时按 Jump 开 0.25s 窗；成功时球被弹回并进入 **0.15s** 垫球锁，默认 `Glow=true` 时用 `defend.modulate=2.6→白`（0.5s+0.25s 淡回）作反馈（非 Glow 才用 `perfect_outline`）。它是防守成功，不会使 `cur_atk_value=5000000`，因此 HUD 单列为“完美拦网”，不计入弹反成功/普通保护，也不双计。**0.3.8 起按用户拍板：完美拦网成功保留当前连弹（不清零、不 +1），球回陪练半场即结束本拍机会并继续下一球；普通保护/空摘仍清零连弹，平扣弹反仍 +1。** 锁内 BT 的 helper/陪练发垫球前会检测并等待。
- **先预演再出手**：陪练的球路解算与游戏球物理一致（步长 1/60、场上球重 1000、重力、阻力、主攻侧旋等），在球可扣到的帧用当前球状态现算方案（满力角度搜索，最多 2 个候选目标），确认不撞网、落点在界内、飞行窗口内球速仍够弹反、并且按你的移动速度能赶到；拦网/落点会参考对方站位（深区/近网/空档/最深角）与你是否在网前起跳举臂。参数参考高质量对局回放里各玩家的站位、二传高度、扣球点、落点分布、空摘率、二段跳和拦网处理；helper 预测/救援有 6 帧节流与缓存，单帧约 8–11 µs，避免手机上掉帧影响弹反。
- **临时替换我方两人**：为了不让原版 AI 抢你的练习球，我方队友与对方三人的 ActionNode AI 都会关闭（因此 0.73 新增的 Apocalypse AI 完美拦网不会在训练中触发；BT 不调用 `request_perfect_block_ai`），由 Mod 控制他们；离开训练后恢复原版 AI/状态（由原版 AI 按 0.73 规则接管）。
- **不改正式数据**：训练期间关闭加分、不写正式存档、不影响联机；退出训练会恢复测速时改动的全局状态（计分、发球人、跳过落地等待、游戏模式、对手 AI 等）。
- **单机 Train**：本训练只在单机 Train 状态生效；0.70 新增的在线主机延迟补偿、客机本地物理与训练无关。若以后扩展联机训练需要重新校准。

---

## 兼容性与已知限制

- 适配 **0.73.1 / 0.73.2**（Steam 0.73.1 Windows headless + 恢复的 0.73.2 源 PC 工具场景 Godot 4.6 headless 隔离实测；不等同手机实机/真人手感）；**不兼容、不验证旧版**（0.72.10 及更早不再作为支持目标；0.73.0 按同0.73.1旧门槛兼容但本轮未重跑；源码中的防御式 `has_method`/`has_signal` 不构成旧版兼容承诺）。0.73.2 的面板/策略/统计感知 `no_parry_zone_percent`，0.73.1 不会收到该未知键。
- **训练内比赛设置限制（强制）**：场地/网高/球大小固定 `1.0`；`serve_rotation` 强制关闭；`back_row_count` 仅支持 `0–1`（更高自动限 1）；`back_row_line_percent` 0–100 可用；`match_count`/`regular_set_score`/`final_set_score` 可填但不参与 BT 训练计分/结束；**0.73.2 新增 `no_parry_zone_percent` 训练中固定0（可练所有来球），用户原值保存并在退出恢复**。真实设置面板会置灰/限上限/禁用禁区控件并显示说明；训练前被覆盖的原值在退出时恢复，训练中允许的修改保留。
- **弹反门槛与禁区**：0.73.1 原生 `>1500`、0.73.2 原生 `>2000` 均由运行时探测；0.73.2 禁区方向/范围遵循原生（正数从网前、负数从底线），BT 只在原生 `is_parry_ball && !is_parry_forbidden` 时给“可弹反”提示、建立机会或让导演出手；1500–2000（在0.73.2）与禁区内不会计弹反成功/连弹或假装发起一触攻。训练外原版对局的禁区设置完全由游戏原生决定；BT 只在训练期间覆写并恢复。
- **后排规则边界**：标准阵容（含默认 own_role=Main 与后排线0–100）已适配并实测；后排人数≥2 因 3 人阵容至少需 2 名前排而限制为1；双主攻/全主攻等实验阵容在后排1下无非法攻/报错，但进攻转化偏低、系统重发多，未调校，不属于推荐组合。
- **AI 炼狱完美拦网**：BT 训练内不启用原版 ActionNode，故不会由 Apocalypse AI 主动完美拦网；这不是兼容报错，而是现行训练接管设计。若要让陪练也使用原生 AI 完美拦网，需另立功能并确认平衡/统计口径。
- 第一版仅做 **弹反训练**；定点喂球热身、接扣球、拦网、发球落点等其他科目不在本版内。
- 没有联机训练和延迟模拟。
- 陪练的“落点偏好”是偏好而非保证：太深或当前球位下物理上无法同时满足“落在偏好区域”和“落点附近球速达到当前版本原生弹反门槛+余量”（0.73.2 ≥2050；0.73.1 ≥1550）时，会自动收近落点。
- 训练内会屏蔽慢动作；退出训练后恢复游戏原本的慢动作表现。
- 发球后请像正常对局一样移动、冲刺到落点前方；对手扣球速度较快，弹反按键需要有一点提前量（和游戏原本弹反一致）。
- 第一版不显示时机条；辅助提示只显示预测落点区域和当前来球速度。
- 0.4.0 完美拦网口径：不计入“弹反成功”，只单列“完美拦网”；成功后保留当前连弹（不改 combo 数值、不 +1），但若之后未把球送回/己方回合失误仍按原回合失误规则清零；普通保护/空摘仍中断连弹。0.15s 锁期、Glow 视觉为原生表现，真实手机触控/高延迟/听感与渲染未测。
- 0.4.1 原生弹反边界/禁区与导演分支采用直接调用原生 `atk_add_force` 的合成球位探针；未做真人按键帧级动作验收、未在真实 Steam 0.73.2 安装或 Android 真机运行。

---

## 文件

- `config.json`：Mod 元信息（`aux_script` 指向 `BetterTraining.gd`）。
- `BetterTraining.gd`：入口、设置页、HUD、结算、统计、队友补位与状态恢复。
- `TrainingDirector.gd`：陪练导演（接发、二传、攻手真扣、拦网读秒、线路偏好）。
- `Trajectory.gd`：球物理预测、传球/扣球方向解算与可练性校验。
