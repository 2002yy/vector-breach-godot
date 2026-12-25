extends CanvasLayer

const Appearance = preload("res://scripts/characters/CharacterAppearance.gd")
const LocalClassicMaps = preload("res://scripts/level/LocalClassicMaps.gd")
const HelpPanel = preload("res://scripts/ui/PlayerHelpPanel.gd")
const LobbyView = preload("res://scripts/ui/LobbyMenuView.gd")
const MenuStyle = preload("res://scripts/ui/TacticalMenuStyle.gd")
var loading_status: PanelContainer
var _appearance_choices: Dictionary = {}

const PlayerGuide = preload("res://scripts/ui/PlayerGuide.gd")

signal start_pressed
signal resume_pressed
signal return_to_maps_pressed
signal map_selected(index: int)
signal settings_changed(snapshot: Dictionary)
signal team_selected(team: String)

var _lobby := LobbyView.new()
var _preview_camera: Camera3D
var _static_background: TextureRect
var _friendly_fire_toggle: CheckButton
var _friendly_rule_note: Label
var _ai_mode_select: OptionButton
var _bot_difficulty_select: OptionButton
var _bot_personality_select: OptionButton
var _bot_observation_select: OptionButton
var _loading_active := false

const AI_MODE_OPTIONS := [
	["classic", "经典 AI（原有固定行为）"],
	["team_brain", "新 AI · 团队脑"],
	["bot_decision", "新 AI · 效用决策"],
	["full", "新 AI · 团队脑 + 效用决策"],
]
const BOT_DIFFICULTY_OPTIONS := [["easy", "简单"], ["normal", "普通"], ["hard", "困难"]]
const BOT_PERSONALITY_OPTIONS := [
	["off", "关闭"],
	["fixed:assault", "固定 · 突击"],
	["fixed:cautious", "固定 · 谨慎"],
	["fixed:cooperative", "固定 · 协作"],
	["mixed", "混合阵容（每名 AI 按种子确定性分配）"],
]
const BOT_OBSERVATION_OPTIONS := [
	["off", "关闭（经典固定扫描）"],
	["auto", "跟随性格（自动）"],
	["calm", "自然 · 平静"],
	["balanced", "自然 · 均衡"],
	["vigilant", "自然 · 警觉"],
]

@onready var title_label: Label = $MenuPanel/Margin/VBox/Title
@onready var preview_rect: TextureRect = $MenuPanel/Margin/VBox/Preview
@onready var description_label: RichTextLabel = $MenuPanel/Margin/VBox/Description
@onready var map_select: OptionButton = $MenuPanel/Margin/VBox/Controls/MapRow/MapSelect
@onready var team_select: OptionButton = $MenuPanel/Margin/VBox/Controls/TeamRow/TeamSelect
@onready var g2_hint: Label = $MenuPanel/Margin/VBox/Controls/G2Hint
@onready var start_button: Button = $MenuPanel/Margin/VBox/Buttons/StartButton
@onready var resume_button: Button = $MenuPanel/Margin/VBox/Buttons/ResumeButton
@onready var hint_label: Label = $MenuPanel/Margin/VBox/Hints
@onready var sensitivity_slider: HSlider = $MenuPanel/Margin/VBox/Settings/SensitivityRow/Sensitivity
@onready var sensitivity_value: Label = $MenuPanel/Margin/VBox/Settings/SensitivityRow/Value
@onready var volume_slider: HSlider = $MenuPanel/Margin/VBox/Settings/VolumeRow/Volume
@onready var volume_value: Label = $MenuPanel/Margin/VBox/Settings/VolumeRow/Value
@onready var crosshair_gap_slider: HSlider = $MenuPanel/Margin/VBox/Settings/CrosshairGapRow/Gap
@onready var crosshair_size_slider: HSlider = $MenuPanel/Margin/VBox/Settings/CrosshairSizeRow/Size
@onready var dynamic_crosshair_toggle: CheckButton = $MenuPanel/Margin/VBox/Settings/DynamicCrosshair
@onready var radar_range_slider: HSlider = $MenuPanel/Margin/VBox/Settings/RadarRangeRow/Range
@onready var radar_range_value: Label = $MenuPanel/Margin/VBox/Settings/RadarRangeRow/Value
@onready var radar_rotates_toggle: CheckButton = $MenuPanel/Margin/VBox/Settings/RadarRotates

var _map_options: Array = []
var _selected_map_index: int = 2
var _show_archive: bool = false
var _help_label: RichTextLabel
var _settings_panel: PanelContainer
var _return_to_maps_button: Button

func _ready() -> void:
	start_button.pressed.connect(func() -> void: start_pressed.emit())
	resume_button.pressed.connect(func() -> void: resume_pressed.emit())
	map_select.item_selected.connect(func(index: int) -> void:
		_selected_map_index = map_select.get_item_id(index)
		map_selected.emit(_selected_map_index)
	)
	var archive_toggle := CheckButton.new()
	archive_toggle.name = "ArchiveToggle"
	archive_toggle.text = "开发测试地图"
	archive_toggle.hide()
	$MenuPanel/Margin/VBox/Controls.add_child(archive_toggle)
	archive_toggle.toggled.connect(func(enabled: bool) -> void:
		_show_archive = enabled
		for index in range(_map_options.size()):
			if _is_test_map(String(_map_options[index]["id"])) == enabled:
				_selected_map_index = index
				break
		_refresh_map_options()
		map_selected.emit(_selected_map_index)
	)
	_create_help_panel()
	_create_settings_panel()
	_return_to_maps_button = Button.new()
	_return_to_maps_button.name = "ReturnToMaps"
	_return_to_maps_button.text = "结束当前对局，返回选图"
	_return_to_maps_button.custom_minimum_size.y = 42
	$MenuPanel/Margin/VBox.add_child(_return_to_maps_button)
	$MenuPanel/Margin/VBox.move_child(_return_to_maps_button, $MenuPanel/Margin/VBox/Buttons.get_index())
	_return_to_maps_button.pressed.connect(func() -> void: return_to_maps_pressed.emit())
	team_select.item_selected.connect(func(index: int) -> void: team_selected.emit("T" if index == 0 else "CT"))
	team_select.select(0 if GameState.player_team == "T" else 1)
	update_g2_hint()
	_load_settings_controls(UserSettings.get_snapshot())
	for slider in [sensitivity_slider, volume_slider, crosshair_gap_slider, crosshair_size_slider, radar_range_slider]:
		slider.value_changed.connect(_on_setting_control_changed)
	dynamic_crosshair_toggle.toggled.connect(func(_enabled: bool) -> void: _emit_settings())
	radar_rotates_toggle.toggled.connect(func(_enabled: bool) -> void: _emit_settings())
	_lobby.build(self)
	loading_status = preload("res://scripts/ui/LoadingStatus.gd").new()
	$MenuPanel/Margin/VBox.add_child(loading_status)
	$MenuPanel/Margin/VBox.move_child(loading_status, start_button.get_parent().get_index() + 1)
	_static_background = TextureRect.new()
	_static_background.name = "MapBackground"
	_static_background.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_static_background.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	_static_background.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_static_background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_static_background)
	move_child(_static_background, 0)
	_preview_camera = preload("res://scripts/ui/LobbyMapCamera.gd").new()
	_preview_camera.name = "LobbyMapCamera"
	add_child(_preview_camera)
	get_viewport().size_changed.connect(_fit_overlay_layout)
	_fit_overlay_layout()

func set_map_options(options: Array, selected_index: int) -> void:
	_map_options = options
	_selected_map_index = selected_index
	_refresh_map_options()
	update_g2_hint()

func _refresh_map_options() -> void:
	map_select.clear()
	for index in range(_map_options.size()):
		var option: Dictionary = _map_options[index]
		var level_id := String(option["id"])
		var classic_research := LocalClassicMaps.is_classic(level_id)
		if _is_test_map(level_id) != _show_archive:
			continue
		var category := "比赛" if level_id == "gatehouse" else ("练习" if level_id in ["foundry-reforged", "training-range"] else ("经典研究" if classic_research else "开发测试"))
		map_select.add_item("【%s】%s" % [category, String(option["name"])], index)
		if index == _selected_map_index:
			map_select.select(map_select.item_count - 1)

func _is_test_map(level_id: String) -> bool:
	return level_id in ["depot", "core-vault", "test-collision-room"]

func _create_settings_panel() -> void:
	_settings_panel = PanelContainer.new()
	_settings_panel.name = "SettingsPanel"
	_settings_panel.add_theme_stylebox_override("panel", MenuStyle.box(Color("131a1e")))
	_settings_panel.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	_settings_panel.offset_left = -610
	_settings_panel.offset_right = -32
	_settings_panel.offset_top = 70
	_settings_panel.offset_bottom = 640
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_settings_panel.add_child(scroll)
	var margin := MarginContainer.new()
	margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for side in ["left", "top", "right", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 24)
	scroll.add_child(margin)
	$MenuPanel/Margin/VBox/Settings.reparent(margin)
	_friendly_fire_toggle = CheckButton.new()
	_friendly_fire_toggle.name = "FriendlyFire"
	_friendly_fire_toggle.text = "允许队友伤害"
	_friendly_fire_toggle.toggled.connect(func(_value: bool) -> void: _emit_settings())
	margin.get_child(0).add_child(_friendly_fire_toggle)
	_friendly_rule_note = Label.new()
	_friendly_rule_note.name = "FriendlyFireRule"
	_friendly_rule_note.add_theme_font_size_override("font_size", 13)
	_friendly_rule_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	margin.get_child(0).add_child(_friendly_rule_note)

	for appearance_team in ["CT", "T"]:
		var row := HBoxContainer.new()
		var label := Label.new()
		label.text = "防守方外观" if appearance_team == "CT" else "进攻方外观"
		label.custom_minimum_size.x = 160
		row.add_child(label)
		var choice := OptionButton.new()
		choice.name = appearance_team + "Appearance"
		for id in Appearance.PROFILES[appearance_team]:
			choice.add_item(Appearance.NAMES[id] + ("" if Appearance.available(id) else "（本机未安装）"))
		choice.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(choice)
		margin.get_child(0).add_child(row)
		_appearance_choices[appearance_team] = choice
		choice.item_selected.connect(func(_index: int) -> void: _emit_settings())
	var appearance_hint := Label.new()
	appearance_hint.text = "所选外观用于你的第一人称袖子和手套。\n同队 AI 轮换三套角色外观。"
	appearance_hint.add_theme_font_size_override("font_size", 16)
	margin.get_child(0).add_child(appearance_hint)
	var ai_heading := Label.new()
	ai_heading.name = "AiSettingsHeading"
	ai_heading.text = "AI 对局设置（更改后下一回合或下一场生效）"
	ai_heading.add_theme_font_size_override("font_size", 17)
	margin.get_child(0).add_child(ai_heading)
	_ai_mode_select = _add_ai_option_row(
		margin.get_child(0), "AI 模式", "AiMode", AI_MODE_OPTIONS
	)
	_bot_difficulty_select = _add_ai_option_row(
		margin.get_child(0), "AI 难度", "BotDifficulty", BOT_DIFFICULTY_OPTIONS
	)
	_bot_personality_select = _add_ai_option_row(
		margin.get_child(0), "AI 性格", "BotPersonality", BOT_PERSONALITY_OPTIONS
	)
	_bot_observation_select = _add_ai_option_row(
		margin.get_child(0), "AI 观察风格", "BotObservation", BOT_OBSERVATION_OPTIONS
	)
	for control in [
		_ai_mode_select, _bot_difficulty_select, _bot_personality_select,
		_bot_observation_select,
	]:
		control.item_selected.connect(func(_index: int) -> void: _emit_settings())
	var ai_hint := Label.new()
	ai_hint.name = "AiSettingsHint"
	ai_hint.add_theme_font_size_override("font_size", 13)
	ai_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	ai_hint.text = (
		"经典 AI 保留原有固定分工；新 AI 可选团队脑、效用决策或两者同开。\n"
		+ "难度与性格对双方 AI 生效；混合阵容让每名 AI 按对局种子确定性分配性格，\n"
		+ "观察风格默认关闭经典扫描；跟随性格按谨慎/突击/协作映射平静/警觉/均衡，\n"
		+ "也可单独指定；难度、性格、观察风格与武器分工相互独立；不改变血量、伤害、移动物理与视野规则。"
	)
	margin.get_child(0).add_child(ai_hint)
	var close_button := Button.new()
	close_button.text = "完成设置"
	margin.get_child(0).add_child(close_button)
	close_button.pressed.connect(func() -> void: _toggle_settings(false))
	var developer_button := Button.new()
	developer_button.name = "DeveloperMaps"
	developer_button.text = "高级：开发与回归地图"
	margin.get_child(0).add_child(developer_button)
	developer_button.pressed.connect(func() -> void:
		_toggle_settings(false)
		_show_archive = not _show_archive
		_refresh_map_options()
		_lobby.show_picker(true)
	)
	add_child(_settings_panel)
	_settings_panel.hide()
	var settings_button := Button.new()
	settings_button.name = "SettingsButton"
	settings_button.text = "游戏设置"
	settings_button.custom_minimum_size.y = 42
	$MenuPanel/Margin/VBox.add_child(settings_button)
	$MenuPanel/Margin/VBox.move_child(settings_button, $MenuPanel/Margin/VBox/Buttons.get_index())
	settings_button.pressed.connect(func() -> void: _toggle_settings(not _settings_panel.visible))

func _add_ai_option_row(
	parent: Control, label_text: String, control_name: String, options: Array
) -> OptionButton:
	var row := HBoxContainer.new()
	row.name = control_name + "Row"
	var label := Label.new()
	label.text = label_text
	label.custom_minimum_size.x = 160
	row.add_child(label)
	var choice := OptionButton.new()
	choice.name = control_name
	for item in options:
		choice.add_item(String(item[1]))
	choice.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(choice)
	parent.add_child(row)
	return choice


func _toggle_settings(enabled: bool) -> void:
	_settings_panel.visible = enabled
	$PlayerHelp.hide()
	if _lobby.hero != null:
		_lobby.picker.hide()
		_lobby.hero.visible = not enabled

func toggle_player_help() -> void:
	if _settings_panel.visible:
		_toggle_settings(false)
	$PlayerHelp.visible = not $PlayerHelp.visible
	_lobby.picker.hide()
	_lobby.hero.visible = not $PlayerHelp.visible
	if $PlayerHelp.visible:
		$PlayerHelp.call("select_tab", 0)

func _create_help_panel() -> void:
	var panel := HelpPanel.new()
	panel.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	panel.anchor_bottom = 1.0
	panel.offset_left = -660
	panel.offset_right = -32
	panel.offset_top = 42
	panel.offset_bottom = -32
	_help_label = panel.body
	add_child(panel)
	var help_button := Button.new()
	help_button.name = "HelpButton"
	help_button.text = "操作与回合说明 [F1]"
	help_button.custom_minimum_size.y = 42
	$MenuPanel/Margin/VBox.add_child(help_button)
	$MenuPanel/Margin/VBox.move_child(help_button, $MenuPanel/Margin/VBox/Buttons.get_index())
	help_button.pressed.connect(toggle_player_help)
	panel.closed.connect(func() -> void:
		help_button.grab_focus()
		_lobby.hero.show()
	)

func dismiss_overlay() -> bool:
	if $PlayerHelp.visible:
		$PlayerHelp.hide()
		_lobby.hero.show()
		return true
	if _settings_panel.visible:
		_toggle_settings(false)
		return true
	if _lobby.picker != null and _lobby.picker.visible:
		_lobby.show_picker(false)
		return true
	return false

func update_g2_hint() -> void:
	var next_match := GameState.match_serial + 1
	var recommended_side := "T" if next_match % 2 == 1 else "CT"
	g2_hint.text = "第 %d 场 · 建议选择%s" % [next_match, "进攻方" if recommended_side == "T" else "防守方"]
	team_select.select(0 if recommended_side == "T" else 1)
	if _lobby.hero != null:
		_lobby.select_team(recommended_side)

func select_team(team: String) -> void:
	team_select.select(0 if team == "T" else 1)
	_lobby.select_team(team)

func set_map_details(option: Dictionary, can_resume: bool) -> void:
	if not _loading_active:
		loading_status.clear()
	_show_archive = _is_test_map(String(option["id"]))
	$MenuPanel/Margin/VBox/Controls/ArchiveToggle.set_pressed_no_signal(_show_archive)
	for index in range(_map_options.size()):
		if String(_map_options[index]["id"]) == String(option["id"]):
			_selected_map_index = index
			break
	_refresh_map_options()
	title_label.text = "矢量突袭"
	var is_research := LocalClassicMaps.is_classic(String(option["id"]))
	var is_match := String(option["id"]) == "gatehouse" or is_research
	description_label.text = "[font_size=24][b]%s[/b][/font_size]\n\n%s" % [String(option["name"]), String(option["recommended_use"])]
	$MenuPanel/Margin/VBox/Subtitle.hide()
	$MenuPanel/Margin/VBox/Controls/TeamRow.visible = is_match
	g2_hint.hide()
	start_button.text = "重新开始比赛" if can_resume and is_match else ("重新开始练习" if can_resume else ("开始 3 对 3 比赛" if is_match else "开始练习"))
	if is_research and not can_resume:
		start_button.text = "开始 5 对 5 爆破"
		description_label.text = "[font_size=24][b]%s[/b][/font_size]\n\n你 + 四名 AI 队友，对五名敌人。\n手枪 + $800 开局；购买后点就绪即可开战。" % String(option["name"])
	hint_label.text = "试玩 2026.12   ·   F1 操作帮助"
	$PlayerHelp.call("set_context", String(option.id))
	var preview_path: String = String(option["preview"])
	# These legacy maps shared an unrelated courtyard thumbnail. Show the
	# actual loaded world behind the menu instead of a misleading reference.
	preview_rect.visible = false
	if not preview_path.is_empty() and ResourceLoader.exists(preview_path):
		preview_rect.texture = load(preview_path)
	else:
		preview_rect.texture = null
	resume_button.visible = can_resume
	_return_to_maps_button.visible = can_resume
	map_select.disabled = can_resume
	$MenuPanel/Margin/VBox/Controls/ArchiveToggle.disabled = can_resume
	map_select.tooltip_text = "先结束当前对局，再选择新地图" if can_resume else ""
	description_label.visible = false
	_lobby.update(option, can_resume)
	_static_background.texture = LobbyView.background(option)
	_static_background.visible = not can_resume and _static_background.texture != null
	MenuStyle.button(start_button, not can_resume)
	MenuStyle.button(resume_button, can_resume)

func set_loading(active: bool) -> void:
	_loading_active = active
	start_button.disabled = active
	resume_button.disabled = active
	_return_to_maps_button.disabled = active
	_lobby.map_card.disabled = active or resume_button.visible
	for button in _lobby.team_buttons.values():
		button.disabled = active or resume_button.visible
	if active:
		_lobby.show_picker(false)
		loading_status.update_stage("map")
		start_button.text = "正在准备对局…"
		hint_label.text = "正在加载所选地图，请稍候"
	elif not _map_options.is_empty():
		set_map_details(_map_options[_selected_map_index], resume_button.visible)

func set_loading_stage(stage: String, completed: int = 0, total: int = 0) -> void:
	if _loading_active:
		loading_status.update_stage(stage, completed, total)

func show_loading_error(reason: String) -> void:
	loading_status.show_failure(reason)
	start_button.text = "重试对局"

func set_match_summary(snapshot: Dictionary, record_path: String) -> void:
	description_label.show()
	_lobby.hero.hide()
	title_label.text = "比赛结算"
	var result_labels := {"player_win": "玩家小队获胜", "opponent_win": "对手小队获胜", "draw": "平局"}
	description_label.text = (
		"[color=#dbc774][font_size=14]%s %dV%d[/font_size][/color]\n"
		+ "[font_size=25][b]%s[/b][/font_size]\n\n"
		+ "玩家小队 %d  :  %d 对手小队\n"
		+ "常规 %d 回合 · 加时 %d 回合\n\n"
		+ "[color=#aaa98f]记录[/color]  %s"
	) % [
		String(snapshot.get("level_name", snapshot.get("level_id", "竞技比赛"))),
		int(snapshot.get("team_size", 3)), int(snapshot.get("team_size", 3)),
		String(result_labels.get(String(snapshot.get("result", "")), "比赛结束")),
		int(snapshot.get("player_score", 0)), int(snapshot.get("opponent_score", 0)),
		int(snapshot.get("regulation_rounds", 0)), int(snapshot.get("overtime_rounds", 0)),
		record_path,
	]
	start_button.text = "开始新比赛"
	resume_button.visible = false
	update_g2_hint()

func set_menu_visible(visible_state: bool) -> void:
	visible = visible_state
	if not visible_state:
		if _preview_camera != null and _preview_camera.current:
			_preview_camera.clear_current(false)
			get_parent().get_node("Player").call("get_camera_node").make_current()
		$PlayerHelp.hide()
		_settings_panel.hide()
		_lobby.picker.hide()
		_lobby.hero.show()

func frame_map_preview(data: Dictionary) -> void:
	_preview_camera.call("frame_level", data, GameState.player_spawn)

func _fit_overlay_layout() -> void:
	var width := get_viewport().get_visible_rect().size.x
	var height := get_viewport().get_visible_rect().size.y
	_settings_panel.offset_bottom = minf(640.0, height - 32.0)
	$PlayerHelp.offset_left = -minf(700.0, width - 432.0)
	$PlayerHelp.offset_top = maxf(24.0, (height - 660.0) * 0.5)
	$PlayerHelp.offset_bottom = -maxf(24.0, (height - 660.0) * 0.5)
	_lobby.picker.offset_left = -minf(920.0, width - 432.0)
	_lobby.picker_grid.columns = 3 if width >= 1450.0 else 2

func _load_settings_controls(snapshot: Dictionary) -> void:
	sensitivity_slider.set_value_no_signal(float(snapshot.get("mouse_sensitivity_multiplier", 1.0)))
	volume_slider.set_value_no_signal(float(snapshot.get("master_volume", 0.8)) * 100.0)
	crosshair_gap_slider.set_value_no_signal(float(snapshot.get("crosshair_gap", 7.0)))
	crosshair_size_slider.set_value_no_signal(float(snapshot.get("crosshair_size", 6.0)))
	dynamic_crosshair_toggle.set_pressed_no_signal(bool(snapshot.get("dynamic_crosshair", true)))
	radar_range_slider.set_value_no_signal(float(snapshot.get("radar_range", 24.0)))
	radar_rotates_toggle.set_pressed_no_signal(bool(snapshot.get("radar_rotates", true)))
	_friendly_fire_toggle.set_pressed_no_signal(bool(snapshot.get("friendly_fire", false)))
	for appearance_team in ["CT", "T"]:
		var key := "ct_appearance" if appearance_team == "CT" else "t_appearance"
		var choices: Array = Appearance.PROFILES[appearance_team]
		_appearance_choices[appearance_team].select(maxi(0, choices.find(snapshot.get(key, choices[0]))))
	_select_option_by_id(
		_ai_mode_select, AI_MODE_OPTIONS, String(snapshot.get("ai_mode", "classic")), 0
	)
	_select_option_by_id(
		_bot_difficulty_select,
		BOT_DIFFICULTY_OPTIONS,
		String(snapshot.get("bot_difficulty", "normal")),
		1
	)
	var personality_mode := String(snapshot.get("bot_personality_mode", "off"))
	var personality_id := "off"
	if personality_mode == "mixed":
		personality_id = "mixed"
	elif personality_mode == "fixed":
		personality_id = "fixed:" + String(snapshot.get("bot_personality", "assault"))
	_select_option_by_id(
		_bot_personality_select, BOT_PERSONALITY_OPTIONS, personality_id, 0
	)
	_select_option_by_id(
		_bot_observation_select,
		BOT_OBSERVATION_OPTIONS,
		String(snapshot.get("bot_observation_mode", "off")),
		0
	)
	_update_setting_labels()


func _select_option_by_id(
	choice: OptionButton, options: Array, option_id: String, fallback_index: int
) -> void:
	for index in range(options.size()):
		if String(options[index][0]) == option_id:
			choice.select(index)
			return
	choice.select(clampi(fallback_index, 0, maxi(0, options.size() - 1)))

func _on_setting_control_changed(_value: float) -> void:
	_emit_settings()

func _emit_settings() -> void:
	var personality_choice := String(
		BOT_PERSONALITY_OPTIONS[_bot_personality_select.selected][0]
	)
	var personality_mode := personality_choice
	var personality := "assault"
	if personality_choice.begins_with("fixed:"):
		personality_mode = "fixed"
		personality = personality_choice.trim_prefix("fixed:")
	elif personality_choice == "mixed":
		personality_mode = "mixed"
	var snapshot := {
		"mouse_sensitivity_multiplier": sensitivity_slider.value,
		"master_volume": volume_slider.value / 100.0,
		"crosshair_gap": crosshair_gap_slider.value,
		"crosshair_size": crosshair_size_slider.value,
		"dynamic_crosshair": dynamic_crosshair_toggle.button_pressed,
		"radar_range": radar_range_slider.value,
		"radar_rotates": radar_rotates_toggle.button_pressed,
		"friendly_fire": _friendly_fire_toggle.button_pressed,
		"ct_appearance": Appearance.profile_for("CT", _appearance_choices["CT"].selected),
		"t_appearance": Appearance.profile_for("T", _appearance_choices["T"].selected),
		"ai_mode": String(AI_MODE_OPTIONS[_ai_mode_select.selected][0]),
		"bot_difficulty": String(
			BOT_DIFFICULTY_OPTIONS[_bot_difficulty_select.selected][0]
		),
		"bot_personality_mode": personality_mode,
		"bot_personality": personality,
		"bot_observation_mode": String(
			BOT_OBSERVATION_OPTIONS[_bot_observation_select.selected][0]
		),
	}
	_update_setting_labels()
	settings_changed.emit(snapshot)

func _update_setting_labels() -> void:
	_friendly_rule_note.text = "友伤：默认关闭；包含子弹、刀、爆炸和燃烧。对局内更改下回合生效。"
	sensitivity_value.text = "%.2f 倍" % sensitivity_slider.value
	volume_value.text = "%d%%" % int(volume_slider.value)
	radar_range_value.text = "%d 米" % int(radar_range_slider.value)
