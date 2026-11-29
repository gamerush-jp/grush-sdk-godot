extends RefCounted

## GameRush のサーバの時刻。端末の時計を進めても変わらないので、ログインボーナスや日替わりの判定に使う。

const Result := preload("res://addons/grush_sdk/grush_result.gd")
const Call := preload("res://addons/grush_sdk/grush_call.gd")

## サーバの時刻を読める [method get_server_time] を持つランタイムの版数。
const SERVER_TIME_PROTOCOL_VERSION := 16

var _grush: Node
var _backend: RefCounted


func _init(grush: Node, backend: RefCounted) -> void:
	_grush = grush
	_backend = backend


## サーバの今の時刻を読む。値は `server_time_ms`（UNIX 時刻のミリ秒の int）を持つ。呼ぶたびにサーバへ問い合わせ、
## 往復の時間の半分を足した値を返す。誤差は往復の時間の半分まで。
## [br]読めなかったときに端末の時計で答えることはしない。サーバへ届かないときは unavailable、2 秒に 1 回より多く
## 呼ぶと（続けて 3 回までは通る）rateLimited、ランタイムの版数が [constant SERVER_TIME_PROTOCOL_VERSION] 未満の
## ときと GameRush の外では unsupported。毎フレーム読むなら、読んだ値と [method Time.get_ticks_msec] の差を持って
## 見積もる。モックは端末の時計を返す。
func get_server_time() -> Dictionary:
	if not _grush.is_available() or _grush.protocol_version() < SERVER_TIME_PROTOCOL_VERSION:
		return Result.unsupported()
	var pending := Call.new()
	_backend.call_api(
		"app.getServerTime", {}, func(result: Dictionary) -> void: pending.resolve(result)
	)
	var response: Dictionary = await pending.completed
	if not response["ok"]:
		return response
	var raw: Variant = response["value"]
	var value: Variant = raw.get("serverTimeMs") if raw is Dictionary else null
	# JSON を通った数は float で届く。UNIX 時刻のミリ秒は float の整数の範囲に収まるので、丸めて int にする。
	if not (value is int or value is float) or is_nan(float(value)) or is_inf(float(value)) or value <= 0:
		return Result.failure(Result.CODE_INTERNAL, "GameRush returned an unreadable server time.")
	return Result.ok({"server_time_ms": int(roundf(value))})
