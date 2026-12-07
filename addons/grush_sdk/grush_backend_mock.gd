extends RefCounted

const Result := preload("res://addons/grush_sdk/grush_result.gd")
const MockPeer := preload("res://addons/grush_sdk/grush_mock_peer.gd")
const JsonDepth := preload("res://addons/grush_sdk/grush_json_depth.gd")
const JsText := preload("res://addons/grush_sdk/grush_js_text.gd")
const Manifest := preload("res://addons/grush_sdk/grush_mock_manifest.gd")

const STATE_PATH := GRushMock.STATE_PATH
const STATE_SECTION := GRushMock.STATE_SECTION
# モックが実装している一番新しい機能（抽選の多連）の版数。
const MOCK_PROTOCOL_VERSION := 20
# GameRush と同じ、Studio で定める通知の key の形。
const NOTIFICATION_KEY_PATTERN := "^[a-z0-9][a-z0-9_-]{0,31}\\z"
# GameRush と同じ、Studio で定める実績の key の形。
const ACHIEVEMENT_KEY_PATTERN := "^[a-z0-9][a-z0-9_-]{0,31}\\z"
# 1回の招待で選べる人数の上限。
const INVITE_MAX_RECIPIENTS := 30
# GameRush と同じ mode と部屋コードの形。`$` は末尾の改行の前でも合うので `\z` で終える。
const MODE_PATTERN := "^[A-Za-z0-9._:-]{1,32}\\z"
const ROOM_CODE_PATTERN := "^[A-Za-z0-9]{4,12}\\z"
# GameRush と同じ部屋の定員の既定と上限。join の検査は GameRush と同じにするので、GRushMock.max_peers には合わせない。
const DEFAULT_MAX_PEERS := 8
const MAX_PEERS_LIMIT := 100
const MESH_MAX_PEERS := 16
const TOPOLOGIES := ["mesh", "hub"]

var _members: Array = []
# ゲームと同じ部屋に居たことのある add_peer の相手の疑似 ID（キーだけを使う）。GameRush は今の部屋の相手と最近
# （30 分以内、新しい順に 32 人まで）同じ部屋に居た相手のプロフィールを開く。モックは区切りを持たない。
var _met: Dictionary = {}
var _outgoing_seq: Dictionary = {}
var _local_index := -1
var _consented := false
var _room_code := ""
var _room_serial := 1
# 部屋の定員と形。GameRush の部屋と同じく、無人の部屋へ最初に入った join の設定を覚える。
# add_peer の相手だけがいる部屋は設定を覚えておらず、次の join の設定を受ける。
var _room_max_peers := DEFAULT_MAX_PEERS
var _room_topology := "mesh"
var _room_configured := false
# 今の部屋が部屋コードを渡した join で作った部屋か。GameRush の自動の割り当て（部屋コードを渡さない join）は、
# この部屋を選ばない。
var _room_by_code := false
var _net_handler := Callable()
var _random := RandomNumberGenerator.new()
var _mode_pattern := RegEx.create_from_string(MODE_PATTERN)
var _room_code_pattern := RegEx.create_from_string(ROOM_CODE_PATTERN)
var _notification_key_pattern := RegEx.create_from_string(NOTIFICATION_KEY_PATTERN)
var _achievement_key_pattern := RegEx.create_from_string(ACHIEVEMENT_KEY_PATTERN)


func _init() -> void:
	_random.seed = 20260816
	_consented = bool(_state().get_value(STATE_SECTION, "consent", false))


func is_available() -> bool:
	return true


func protocol_version() -> int:
	return MOCK_PROTOCOL_VERSION


func set_net_event_handler(handler: Callable) -> void:
	_net_handler = handler


func call_api(method: String, params: Dictionary, on_done: Callable) -> void:
	on_done.call_deferred(_handle(method, params))


func send(payload: PackedByteArray, channel: String, to: int) -> void:
	if _local_index < 0:
		return
	route(_local_index, payload, channel, to)


func add_peer(display_name: String, avatar_url: Variant = null) -> RefCounted:
	var index := _next_free_index()
	if index < 0:
		return null
	var peer := MockPeer.new(self)
	peer.index = index
	peer.pseudo_id = "mock-peer-%d" % peer.index
	peer.display_name = display_name
	peer.avatar_url = avatar_url
	if _local_index >= 0:
		_met[peer.pseudo_id] = true
	_members.append({"index": peer.index, "peer": peer})
	_members.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["index"] < b["index"])
	_announce("peerjoin", peer.index, _peer_wire(peer.index))
	return peer


func remove_peer(peer: RefCounted) -> void:
	if peer == null:
		return
	# 新しい部屋へ移って外れた相手の index は、新しい部屋の別の相手が使っていることがある。
	if not _members.any(func(entry: Dictionary) -> bool: return entry.get("peer") == peer):
		return
	_members = _members.filter(func(entry: Dictionary) -> bool: return entry.get("peer") != peer)
	_outgoing_seq.erase(peer.index)
	_forget_config_if_empty()
	_announce("peerleave", peer.index, {})


func raise_room_error(code: String, message: String) -> bool:
	if _local_index < 0:
		return false
	_deliver_local.call_deferred({"kind": "error", "code": code, "message": message})
	return true


# 部屋に残っている相手の送信だけを通す。外された相手は前の部屋に残った扱いになる。
func route_from_peer(peer: RefCounted, payload: PackedByteArray, channel: String, to: int) -> void:
	if _members.any(func(entry: Dictionary) -> bool: return entry.get("peer") == peer):
		route(peer.index, payload, channel, to)


func route(from: int, payload: PackedByteArray, channel: String, to: int) -> void:
	# GameRush の hub の部屋と同じく、非ホストの全員宛てはホスト宛てとして読み、ほかの宛先は捨てる。
	var host := _host_index()
	if _room_topology == "hub" and from != host:
		if to != -1 and to != host:
			if from == _local_index:
				_deliver_local.call_deferred(
					{
						"kind": "error",
						"code": "targetNotAllowed",
						"message": "In a hub room, only the host can be addressed.",
					}
				)
			return
		to = host
	if channel == "unreliable" and _random.randf() < GRushMock.unreliable_drop_rate:
		return
	var seq := int(_outgoing_seq.get(from, 0)) + 1
	_outgoing_seq[from] = seq
	for entry in _members.duplicate():
		var index := int(entry["index"])
		if index == from or (to != -1 and index != to):
			continue
		var message := {
			"kind": "message",
			"from": from,
			"channel": channel,
			"seq": seq,
			"payload": payload.duplicate(),
		}
		var peer: Variant = entry.get("peer")
		if peer != null:
			peer.deliver.call_deferred(message)
		else:
			_deliver_local.call_deferred(message)


func _handle(method: String, params: Dictionary) -> Dictionary:
	# Web 書き出しの SDK と同じく、Godot が JSON に書き出せない深さの値は送る前に断る（grush_json_depth.gd）。
	if not JsonDepth.params_writable(method, params):
		return Result.failure(Result.CODE_INVALID_PARAMS, JsonDepth.unwritable_message(method))
	# Web 書き出しの SDK と同じく、文字列の対になっていないサロゲートを U+FFFD に替えてから扱う（grush_js_text.gd）。
	# そのため GameRush の「対になっていないサロゲートを含む」誤りは Godot からは届かず、モックも確かめない。
	# GameRush の値の数と段数の誤りも、Godot が JSON に書き出せる範囲（grush_json_depth.gd）を上で先に確かめる
	# ので届かない（値の数の上限は GameRush と同じで、段数の上限は GameRush より浅い）。
	params = JsText.sanitized(params)
	match method:
		"player.getSelf":
			return Result.ok(_player_wire(_consented))
		"player.requestProfile":
			return _request_profile()
		"player.revokeProfile":
			_set_consent(false)
			return Result.ok(_player_wire(false))
		"player.requestSignIn":
			# モックはサインインのシートを出さない。ゲストには GameRush と同じく opened を返し、ゲストのままにする。
			return Result.ok({"status": "alreadySignedIn" if GRushMock.signed_in else "opened"})
		"app.getServerTime":
			# モックのサーバはこの端末なので、端末の時計を返す。
			return Result.ok({"serverTimeMs": Time.get_unix_time_from_system() * 1000.0})
		"notifications.schedule":
			return _notification_schedule(params, true)
		"notifications.cancel":
			return _notification_schedule(params, false)
		"achievements.unlock":
			return _achievement_unlock(params)
		"achievements.list":
			return _achievement_list()
		"net.join":
			return _join(params)
		"net.invite":
			return _invite()
		"net.openPeerProfile":
			return _open_peer_profile(params)
		"net.leave":
			_leave()
			return Result.ok(null)
		"leaderboard.list":
			return Result.ok(GRushMockLeaderboards.list_wire())
		"leaderboard.submit":
			return _submit_score(params)
		"leaderboard.top":
			return _leaderboard_page(params, false)
		"leaderboard.aroundMe":
			return _leaderboard_page(params, true)
		"leaderboard.friends":
			return Result.failure(
				Result.CODE_CONSENT_DECLINED,
				"Friend leaderboards require per-game friend consent."
			)
		"playerState.getMine":
			return Result.ok({"state": _mock_player_state})
		"playerState.setMine":
			return _set_player_state(params)
		"playerState.get":
			return Result.ok({"states": GRushMockPlayerStates.get_many(params.get("pseudoIds", []))})
		"playerState.report":
			return GRushMockPlayerStates.handle_report(params)
		"playerState.sample":
			return GRushMockPlayerStates.sample(params, _local_pseudo_id())
		"inbox.send":
			return GRushMockInbox.handle_send(params, _local_pseudo_id())
		"inbox.list":
			return GRushMockInbox.handle_list(params)
		"inbox.markRead":
			return GRushMockInbox.handle_mark_read(params)
		"inbox.remove":
			return GRushMockInbox.handle_remove(params)
		"inbox.report":
			return GRushMockInbox.handle_report(params)
		"trade.create":
			return GRushMockTrades.handle_create(params, _local_pseudo_id())
		"trade.list":
			return GRushMockTrades.handle_list(params, _local_pseudo_id())
		"trade.mine":
			return GRushMockTrades.handle_mine(_local_pseudo_id())
		"trade.accept":
			return GRushMockTrades.handle_accept(params, _local_pseudo_id())
		"trade.cancel":
			return GRushMockTrades.handle_cancel(params, _local_pseudo_id())
		"trade.ack":
			return GRushMockTrades.handle_ack(params, _local_pseudo_id())
		"trade.report":
			return GRushMockTrades.handle_report(params, _local_pseudo_id())
		"shop.products":
			return GRushMockShop.handle_products()
		"shop.purchase":
			return GRushMockShop.handle_purchase(params)
		"shop.purchaseMulti":
			return GRushMockShop.handle_purchase_multi(params)
		"shop.pending":
			return GRushMockShop.handle_pending()
		"shop.ack":
			return GRushMockShop.handle_ack(params)
		"shop.owned":
			return GRushMockShop.handle_owned()
	return Result.failure(
		Result.CODE_UNSUPPORTED, "The mock backend does not implement %s." % method
	)


var _mock_player_state: Variant = null


func _set_player_state(params: Dictionary) -> Dictionary:
	var payload: Variant = params.get("payload", null)
	if not (payload is Dictionary):
		return Result.failure(
			Result.CODE_INVALID_PARAMS, "Player state payload must be a JSON object."
		)
	# サーバと同じく、文字数ではなく UTF-8 のバイト数で数える。
	if JSON.stringify(payload).to_utf8_buffer().size() > 4096:
		return Result.failure(Result.CODE_INVALID_PARAMS, "Player state payload is too large.")
	# rating の項目が無ければ今の値のまま、null なら消す。
	var rating: Variant = _mock_player_state.get("rating") if _mock_player_state is Dictionary else null
	if params.has("rating"):
		rating = params["rating"]
		if rating != null and not GRushMockPlayerStates.is_rating(rating):
			return Result.failure(Result.CODE_INVALID_PARAMS, "Invalid rating.")
	var revision := 1
	if _mock_player_state is Dictionary:
		revision = int(_mock_player_state["revision"]) + 1
	_mock_player_state = {
		"pseudoId": _local_pseudo_id(),
		"payload": payload,
		"revision": revision,
		"rating": null if rating == null else float(rating),
		"updatedAt": "",
	}
	return Result.ok({"state": _mock_player_state})


# 投稿を受ける枠（宣言してあり、止めていない）の定義。無ければ null。list の結果は、投稿を受ける枠だけを並べる。
static func _playable_definition(key: String) -> Variant:
	for board in GRushMockLeaderboards.list_wire()["leaderboards"]:
		if board["key"] == key:
			return board
	return null


# GameRush と同じく、値が有限の数か、int と duration_ms の枠では整数か、duration_ms の枠では負でないかを
# 確かめる。断るなら文言、通すなら空文字を返す。
static func _score_error(value: Variant, value_type: String) -> String:
	if not (value is int or value is float) or not is_finite(float(value)):
		return "Score must be a finite number."
	var number := float(value)
	if value_type != "float" and number != floor(number):
		return "Score must be an integer for this leaderboard."
	if value_type == "duration_ms" and number < 0:
		return "Duration must not be negative."
	return ""


func _submit_score(params: Dictionary) -> Dictionary:
	var key := str(params.get("key", ""))
	if not Manifest.is_key(key):
		return Result.failure(Result.CODE_INVALID_PARAMS, "Invalid leaderboard key.")
	# GameRush と同じく、枠を確かめた後に値を確かめ、値域はその後に確かめる。投稿を受けない枠は、submit が
	# GameRush と同じく先に断る。metadata と operationId の GameRush の誤り（値の数・段数・対になっていない
	# サロゲート）は、_handle の説明のとおり Godot からは届かない。
	var definition: Variant = _playable_definition(key)
	if definition != null:
		var score_error := _score_error(params.get("value", 0.0), str(definition["valueType"]))
		if score_error != "":
			return Result.failure(Result.CODE_INVALID_PARAMS, score_error)
	var outcome := GRushMockLeaderboards.submit(
		key, float(params.get("value", 0.0)), params.get("metadata", null), _local_pseudo_id()
	)
	if outcome.has("error"):
		return Result.failure(Result.CODE_INVALID_PARAMS, str(outcome["message"]))
	return Result.ok(outcome)


func _leaderboard_page(params: Dictionary, around_me: bool) -> Dictionary:
	var key := str(params.get("key", ""))
	if not Manifest.is_key(key):
		return Result.failure(Result.CODE_INVALID_PARAMS, "Invalid leaderboard key.")
	var window := int(params.get("range", 0)) if around_me else int(params.get("limit", 0))
	var outcome := GRushMockLeaderboards.page(
		key, window, int(params.get("offset", 0)), around_me
	)
	if outcome.has("error"):
		return Result.failure(Result.CODE_INVALID_PARAMS, str(outcome["message"]))
	return Result.ok(outcome)


func _request_profile() -> Dictionary:
	if not GRushMock.signed_in:
		return Result.failure(
			Result.CODE_SIGN_IN_REQUIRED, "The player is a guest and has no profile."
		)
	if not GRushMock.grant_profile_consent:
		return Result.failure(
			Result.CODE_CONSENT_DECLINED, "The player declined to share their profile."
		)
	_set_consent(true)
	return Result.ok(_player_wire(true))


# GameRush と同じ順で断る。key の形はランタイムが、サインインと定義の有無は GameRush が確かめる。
func _notification_schedule(params: Dictionary, scheduled: bool) -> Dictionary:
	var key: Variant = params.get("key")
	if not key is String or _notification_key_pattern.search(key) == null:
		return Result.failure(
			Result.CODE_INVALID_PARAMS, "key must be a notification key defined in the GameRush Studio."
		)
	if not GRushMock.signed_in:
		return Result.failure(Result.CODE_SIGN_IN_REQUIRED, "Sign-in is required for notifications.")
	if not GRushMock.notifications.has(key):
		return Result.failure(
			Result.CODE_NOTIFICATION_NOT_FOUND, "No notification is defined for key \"%s\"." % key
		)
	GRushMock.notification_states[key] = scheduled
	return Result.ok({"key": key, "scheduled": scheduled})


# GameRush と同じ順で断る。key の形はランタイムが、サインインと定義の有無は GameRush が確かめる。初めての解除だけ
# newlyUnlocked が true で、その時刻を GRushMock.achievement_unlocks に持つ。トーストは出さない。
func _achievement_unlock(params: Dictionary) -> Dictionary:
	var key: Variant = params.get("key")
	if not key is String or _achievement_key_pattern.search(key) == null:
		return Result.failure(
			Result.CODE_INVALID_PARAMS, "key must be an achievement key defined in the GameRush Studio."
		)
	if not GRushMock.signed_in:
		return Result.failure(Result.CODE_SIGN_IN_REQUIRED, "Sign-in is required to unlock achievements.")
	for definition in _achievement_definitions():
		if definition["key"] != key:
			continue
		var newly_unlocked := not GRushMock.achievement_unlocks.has(key)
		if newly_unlocked:
			GRushMock.achievement_unlocks[key] = int(Time.get_unix_time_from_system() * 1000.0)
		return Result.ok({"newlyUnlocked": newly_unlocked, "achievement": _achievement_wire(definition)})
	return Result.failure(
		Result.CODE_ACHIEVEMENT_NOT_FOUND, "No achievement is defined for key \"%s\"." % key
	)


func _achievement_list() -> Dictionary:
	var achievements: Array = []
	for definition in _achievement_definitions():
		achievements.append(_achievement_wire(definition))
	return Result.ok({"achievements": achievements})


# GRushMock.achievements のうち、GameRush で定められる実績。key の形が合わないものと、前のものと同じ key のものは外す。
func _achievement_definitions() -> Array:
	var definitions: Array = []
	var seen := {}
	for entry in GRushMock.achievements:
		if not entry is Dictionary:
			continue
		var key: Variant = entry.get("key")
		if not key is String or _achievement_key_pattern.search(key) == null or seen.has(key):
			continue
		seen[key] = true
		definitions.append(entry)
	return definitions


# ランタイムが返す実績のうち、SDK が読む項目を同じ形で返す。ゲストはどれも解除していない扱いで、解除していない隠し実績は文言を返さない。
func _achievement_wire(definition: Dictionary) -> Dictionary:
	var key: String = definition["key"]
	var at: Variant = GRushMock.achievement_unlocks.get(key) if GRushMock.signed_in else null
	var hidden_value: Variant = definition.get("hidden")
	var hidden: bool = hidden_value is bool and hidden_value
	var concealed: bool = hidden and at == null
	return {
		"key": key,
		# GameRush の実績は必ずタイトルを持つ。モックで省いたタイトルは key で埋める。
		"title": null if concealed else _achievement_text(definition.get("title"), key),
		"description": null if concealed else _achievement_text(definition.get("description"), null),
		"icon": _achievement_text(definition.get("icon"), "trophy"),
		"hidden": hidden,
		"unlocked": at != null,
		"unlockedAtMs": at,
	}


static func _achievement_text(value: Variant, fallback: Variant) -> Variant:
	return value if value is String and value != "" else fallback


func _set_consent(value: bool) -> void:
	_consented = value
	var config := _state()
	config.set_value(STATE_SECTION, "consent", value)
	config.save(STATE_PATH)


# GameRush の招待のシートの代わり。偽のフレンドを GRushMock.invite_count 人選んで送ったことにする。どこへも送らない。
func _invite() -> Dictionary:
	if _local_index < 0:
		return Result.failure(Result.CODE_UNAVAILABLE, "Join a room before inviting.")
	if not GRushMock.signed_in:
		return Result.failure(Result.CODE_SIGN_IN_REQUIRED, "Sign-in is required to invite.")
	var seats := maxi(0, _capacity() - _members.size())
	var count := mini(mini(GRushMock.invite_count, seats), INVITE_MAX_RECIPIENTS)
	if GRushMock.invite_status == "cancelled" or count <= 0:
		return Result.ok({"status": "cancelled", "count": 0})
	print("[GRushMock] invited %d friend(s) to the room" % count)
	return Result.ok({"status": "sent", "count": count})


# GameRush の部屋の相手のプロフィールのシートの代わり。シートは出さず、GameRush と同じくいつも closed を返す。
# GameRush と違い、空でない文字列ならどれも疑似 ID として読む。モックの相手の疑似 ID は mock-peer-… で、GameRush の
# 疑似 ID の形ではないため。開けるのは、ゲームと同じ部屋に居たことのある相手だけ。
func _open_peer_profile(params: Dictionary) -> Dictionary:
	var pseudo_id: Variant = params.get("pseudoId")
	if not (pseudo_id is String) or pseudo_id == "":
		return Result.failure(Result.CODE_INVALID_PARAMS, "pseudoId must be a peer's pseudoId.")
	if not GRushMock.signed_in:
		return Result.failure(
			Result.CODE_SIGN_IN_REQUIRED, "Sign-in is required to open a player profile."
		)
	if not _met.has(pseudo_id):
		return Result.failure(
			Result.CODE_UNAVAILABLE,
			"Only players in the current room or recently in the same room can be opened."
		)
	print("[GRushMock] opened the profile of %s" % pseudo_id)
	return Result.ok({"status": "closed"})


# GameRush と同じく、今の部屋を先に抜け、失敗しても戻らない。形の誤りはゲームが直すので invalidParams、
# 埋まった部屋は待てば入れるので unavailable で返す。
func _join(params: Dictionary) -> Dictionary:
	_leave()
	var mode: Variant = params.get("mode", "default")
	if not (mode is String) or _mode_pattern.search(mode) == null:
		return Result.failure(Result.CODE_INVALID_PARAMS, "Invalid mode.")
	var requested: Variant = params.get("roomCode")
	if requested != null and (not (requested is String) or _room_code_pattern.search(requested) == null):
		return Result.failure(Result.CODE_INVALID_PARAMS, "Invalid room code.")
	var config := _room_config_of(params)
	if config.is_empty():
		return Result.failure(Result.CODE_INVALID_PARAMS, "Invalid room capacity or topology.")
	# モックにフレンドは居ないので、preferFriends は bool かだけを確かめ、通常の割り当てで入る。
	if params.has("preferFriends") and not (params["preferFriends"] is bool):
		return Result.failure(Result.CODE_INVALID_PARAMS, "Invalid preferFriends.")
	var has_target := params.has("targetRoomSize")
	var target: Variant = params.get("targetRoomSize")
	if has_target and not _is_target_room_size(target, int(config["max_peers"])):
		return Result.failure(Result.CODE_INVALID_PARAMS, "Invalid target room size.")
	if _members.is_empty():
		_room_configured = false
	var mismatched: bool = _room_configured and (
		config["max_peers"] != _room_max_peers or config["topology"] != _room_topology
	)
	var code := "" if requested == null else str(requested).to_upper()
	if mismatched:
		# GameRush は部屋コードで指定した部屋が違う設定で既にあれば roomMismatch で断る。ほかの部屋コードの join は
		# その部屋へ、部屋コードの無い join は設定の合う別の部屋へ入る。
		if requested != null and code == _room_code:
			return Result.failure(
				Result.CODE_INVALID_PARAMS,
				"The room already exists with a different capacity or topology."
			)
		_start_next_room()
	elif requested == null and _room_by_code:
		# GameRush の自動の割り当ては、部屋コードを渡した join が作った部屋を、空きがあっても選ばない。
		_start_next_room()
	_room_max_peers = int(config["max_peers"])
	_room_topology = str(config["topology"])
	if requested == null and has_target and _members.size() >= mini(int(target), _capacity()):
		_start_next_room()
	_room_configured = true
	var index := _next_free_index()
	if index < 0:
		return Result.failure(Result.CODE_UNAVAILABLE, "The mock room is full.")
	if requested != null:
		# 今の部屋と違う部屋コードの join は、その部屋コードの部屋を作ったものとして扱う。今の部屋の部屋コードで
		# 入り直しても、部屋の作られ方は変わらない。
		if code != _room_code:
			_room_by_code = true
		_room_code = code
	elif _room_code == "":
		_room_code = "MOCKROOM"
	var existing: Array = []
	for entry in _members:
		existing.append(_peer_wire(int(entry["index"])))
		var met_peer: Variant = entry.get("peer")
		if met_peer != null:
			_met[met_peer.pseudo_id] = true
	_local_index = index
	_members.append({"index": _local_index, "peer": null})
	_members.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["index"] < b["index"])
	_announce("peerjoin", _local_index, _peer_wire(_local_index))
	return Result.ok({
		"roomId": "mock:%s:%s" % [mode, _room_code],
		"roomCode": _room_code,
		"localPeerIndex": _local_index,
		"peers": existing,
		"hostIndex": _host_index(),
		"epoch": 1,
		"transport": "ws",
		"serverTimeMs": Time.get_unix_time_from_system() * 1000.0,
		"maxPeers": _room_max_peers,
		"topology": _room_topology,
	})


# JSON を通った数は float で届くので、値が整数なら通す。
static func _is_whole_between(value: Variant, low: int, high: int) -> bool:
	if not (value is int or value is float):
		return false
	return value == floorf(value) and value >= low and value <= high


static func _is_target_room_size(value: Variant, max_peers: int) -> bool:
	return _is_whole_between(value, 1, max_peers)


# GameRush と同じく、省略は 8 人の mesh。範囲の外・知らない形・mesh の上限を超える定員は空の Dictionary。
static func _room_config_of(params: Dictionary) -> Dictionary:
	var capacity: Variant = params.get("maxPeers", DEFAULT_MAX_PEERS)
	if not _is_whole_between(capacity, 1, MAX_PEERS_LIMIT):
		return {}
	var shape: Variant = params.get("topology", "mesh")
	if not (shape is String) or not TOPOLOGIES.has(shape):
		return {}
	if shape == "mesh" and int(capacity) > MESH_MAX_PEERS:
		return {}
	return {"max_peers": int(capacity), "topology": shape}


# 作者が満員を試すために GRushMock.max_peers を下げていれば、部屋の定員より小さくても効かせる。
func _capacity() -> int:
	return mini(_room_max_peers, GRushMock.max_peers)


# モックの部屋は1つなので、部屋が目安に届いていれば、どの部屋も目安以上だったことにする。設定の違う部屋と、
# 部屋コードで作った部屋から自動の割り当てで出るときも同じ。ゲームは新しい部屋へ移り、add_peer で作った相手は
# 前の部屋に残る。
func _start_next_room() -> void:
	_members.clear()
	_outgoing_seq.clear()
	_room_serial += 1
	_room_code = "MOCKROOM%d" % _room_serial
	_room_configured = false
	_room_by_code = false


func _leave() -> void:
	if _local_index < 0:
		return
	var leaving := _local_index
	_members = _members.filter(func(entry: Dictionary) -> bool: return entry["index"] != leaving)
	_outgoing_seq.erase(leaving)
	_local_index = -1
	_forget_config_if_empty()
	_announce("peerleave", leaving, {})


# 部屋が空になったら定員と形を忘れ、次に入る join の設定で部屋を作り直す。
func _forget_config_if_empty() -> void:
	if _members.is_empty():
		_room_configured = false


func _announce(kind: String, subject: int, peer: Dictionary) -> void:
	for entry in _members.duplicate():
		if entry.get("peer") != null or int(entry["index"]) == subject:
			continue
		var event := {"kind": kind}
		if kind == "peerjoin":
			event["peer"] = peer
		else:
			event["index"] = subject
		_deliver_local.call_deferred(event)


func _deliver_local(event: Dictionary) -> void:
	if _net_handler.is_valid():
		_net_handler.call(event)


func _next_free_index() -> int:
	for index in range(_capacity()):
		var taken := _members.filter(
			func(entry: Dictionary) -> bool: return int(entry["index"]) == index
		)
		if taken.is_empty():
			return index
	return -1


func _host_index() -> int:
	var host := -1
	for entry in _members:
		var index := int(entry["index"])
		if host < 0 or index < host:
			host = index
	return maxi(host, 0)


func _peer_wire(index: int) -> Dictionary:
	for entry in _members:
		if int(entry["index"]) != index:
			continue
		var peer: Variant = entry.get("peer")
		if peer != null:
			return {
				"index": index,
				"pseudoId": peer.pseudo_id,
				"displayName": peer.display_name,
				"avatarUrl": peer.avatar_url,
			}
		return {
			"index": index,
			"pseudoId": _local_pseudo_id(),
			"displayName": GRushMock.display_name if _consented else null,
			"avatarUrl": GRushMock.avatar_url if _consented else null,
		}
	return {"index": index, "pseudoId": "", "displayName": null, "avatarUrl": null}


func _player_wire(consented: bool) -> Dictionary:
	return {
		"pseudoId": _local_pseudo_id(),
		"isGuest": not GRushMock.signed_in,
		"profileConsent": consented and GRushMock.signed_in,
		"isCreator": GRushMock.is_creator and GRushMock.signed_in,
		"profile": {"displayName": GRushMock.display_name, "avatarUrl": GRushMock.avatar_url},
	}


static func _state() -> ConfigFile:
	var config := ConfigFile.new()
	config.load(STATE_PATH)
	return config


static func _local_pseudo_id() -> String:
	return GRushMock.local_pseudo_id()
