extends RefCounted

## GameRush の Studio で定めた通知（決まった文面と送る時機）を、ゲームの中から予約・取り消す。

const Result := preload("res://addons/grush_sdk/grush_result.gd")
const Call := preload("res://addons/grush_sdk/grush_call.gd")

## [method schedule] と [method cancel] を持つランタイムの版数。
const NOTIFICATIONS_PROTOCOL_VERSION := 17

var _grush: Node
var _backend: RefCounted


func _init(grush: Node, backend: RefCounted) -> void:
	_grush = grush
	_backend = backend


## Studio で定めた通知（[param key] はその名前。英小文字・数字・`_`・`-` の 32 文字まで）を、このプレイヤーについて
## 予約する。予約すると、その通知の起点が今になり、定めた時機（遊んでから決まった時間の後・翌日の決まった時刻）に
## GameRush が通知を届ける。[method cancel] で取り消した通知も、もう一度届くようになる。値は `key` と
## `scheduled`（呼んだ後の状態の bool）を持つ。
## [br]通知を受け取るのは、サインインしていて、アプリで通知を有効にしているプレイヤーだけで、届くかどうかはゲームには
## 分からない。ゲストは signInRequired、Studio で定めていない key は notificationNotFound、形の合わない key は
## invalidParams、2 秒に 1 回より多く呼ぶと（続けて 5 回までは通る）rateLimited、ランタイムの版数が
## [constant NOTIFICATIONS_PROTOCOL_VERSION] 未満のときと GameRush の外では unsupported。モックは
## [member GRushMock.notifications] に置いた key だけを受け、通知は送らない。
func schedule(key: String) -> Dictionary:
	return await _call("notifications.schedule", key)


## このプレイヤーについて、Studio で定めた通知（[param key]）を取り消す。取り消した通知は、次に [method schedule] を
## 呼ぶまでこのプレイヤーには届かない。値と失敗の code は [method schedule] と同じ。
func cancel(key: String) -> Dictionary:
	return await _call("notifications.cancel", key)


func _call(method: String, key: String) -> Dictionary:
	if not _grush.is_available() or _grush.protocol_version() < NOTIFICATIONS_PROTOCOL_VERSION:
		return Result.unsupported()
	var pending := Call.new()
	_backend.call_api(method, {"key": key}, func(result: Dictionary) -> void: pending.resolve(result))
	var response: Dictionary = await pending.completed
	if not response["ok"]:
		return response
	var raw: Variant = response["value"]
	var scheduled: Variant = raw.get("scheduled") if raw is Dictionary else null
	var returned_key: Variant = raw.get("key") if raw is Dictionary else null
	if not scheduled is bool or not returned_key is String:
		return Result.failure(Result.CODE_INTERNAL, "GameRush returned an unreadable notification result.")
	return Result.ok({"key": returned_key, "scheduled": scheduled})
