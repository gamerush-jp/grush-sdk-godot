extends RefCounted

const Result := preload("res://addons/grush_sdk/grush_result.gd")
const Call := preload("res://addons/grush_sdk/grush_call.gd")

## サインインのシートを出す [method request_sign_in] を持つランタイムの版数。
const SIGN_IN_PROTOCOL_VERSION := 16
## [method request_sign_in] の `status`。ゲストにサインインのシートを出した。
const SIGN_IN_OPENED := "opened"
## [method request_sign_in] の `status`。サインイン済みで、シートを出さなかった。
const SIGN_IN_ALREADY_SIGNED_IN := "alreadySignedIn"

var _grush: Node
var _backend: RefCounted


func _init(grush: Node, backend: RefCounted) -> void:
	_grush = grush
	_backend = backend


## 自分のプレイヤー。値は pseudo_id・is_guest・profile_consent・is_creator・display_name・avatar_url を持つ。
## is_creator は、このゲームのオーナーか承諾済みの共同制作者なら true で、GameRush のサーバが決める。
## 作者にだけ見せる表示の出し分けに使う。権限ではない。ゲームは遊ぶ人の手元で動き、書き換えれば true に
## 見せられるので、守りたい操作は GameRush が確かめるもの（ショップのテスト購入など）に任せる。
## ゲストは常に false。
func get_self() -> Dictionary:
	return await _call("player.getSelf")


func request_profile() -> Dictionary:
	return await _call("player.requestProfile")


func revoke_profile() -> Dictionary:
	return await _call("player.revokeProfile")


## ゲストに GameRush のサインインのシートを出す。値は `status` を持ち、シートを出したら
## [constant SIGN_IN_OPENED]、サインイン済みならシートを出さずに [constant SIGN_IN_ALREADY_SIGNED_IN] で、
## どちらもすぐ返る。シートの答えは待たない。
## [br]プレイヤーがサインインすると GameRush はページを読み込み直し、ゲームは最初から起動し直すので、サインインできたかは
## この結果では分からない。次の起動で [method get_self] の `is_guest` を見る。呼ぶ前にセーブしておく。
## [br]プレイヤーの操作（「サインインして続ける」のボタンなど）に応えて呼ぶ。ゲームのスライドが前面にないとき・
## プレイヤーが別の画面（閲覧など）を見ているとき・ほかのシートが出ているときは unavailable。プレイヤーがシートを
## サインインせずに閉じてから 3 分の間と、10 秒に 1 回より多く呼んだときは rateLimited。
## シートを出せない面（埋め込みなど）と、ランタイムの版数が [constant SIGN_IN_PROTOCOL_VERSION] 未満のときと
## GameRush の外では unsupported。
func request_sign_in() -> Dictionary:
	if not _grush.is_available() or _grush.protocol_version() < SIGN_IN_PROTOCOL_VERSION:
		return Result.unsupported()
	var pending := Call.new()
	_backend.call_api(
		"player.requestSignIn", {}, func(result: Dictionary) -> void: pending.resolve(result)
	)
	var response: Dictionary = await pending.completed
	if not response["ok"]:
		return response
	var raw: Variant = response["value"]
	# GameRush が返すのは opened と alreadySignedIn だけ。ほかの形は読めない答えにし、JavaScript と Unity の SDK と
	# 同じく internal で返す。
	var status: String = str(raw.get("status", "")) if raw is Dictionary else ""
	if status != SIGN_IN_OPENED and status != SIGN_IN_ALREADY_SIGNED_IN:
		return Result.failure(Result.CODE_INTERNAL, "GameRush returned an unreadable sign-in result.")
	return Result.ok({"status": status})


func _call(method: String) -> Dictionary:
	if not _grush.is_available():
		return Result.unsupported()
	var pending := Call.new()
	_backend.call_api(method, {}, func(result: Dictionary) -> void: pending.resolve(result))
	var response: Dictionary = await pending.completed
	if not response["ok"]:
		return response
	return Result.ok(_normalize(response["value"]))


static func _normalize(raw: Variant) -> Dictionary:
	var source: Dictionary = raw if raw is Dictionary else {}
	var consent: bool = source.get("profileConsent", false)
	var profile: Variant = source.get("profile", null)
	var display_name: Variant = null
	var avatar_url: Variant = null
	if consent and profile is Dictionary:
		display_name = profile.get("displayName", null)
		avatar_url = profile.get("avatarUrl", null)
	return {
		"pseudo_id": source.get("pseudoId", ""),
		"is_guest": source.get("isGuest", true),
		"profile_consent": consent,
		"is_creator": source.get("isCreator", false) == true,
		"display_name": display_name,
		"avatar_url": avatar_url,
	}
