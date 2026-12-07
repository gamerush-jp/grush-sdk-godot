extends RefCounted

## GameRush の Studio で定めた実績を、ゲームの中から解除し、一覧を読む。何をしたら解除かはゲームが決め、
## GameRush は誰がどの実績を解除したかを記録する。

const Result := preload("res://addons/grush_sdk/grush_result.gd")
const Call := preload("res://addons/grush_sdk/grush_call.gd")

## [method unlock] と [method list] を持つランタイムの版数。
const ACHIEVEMENTS_PROTOCOL_VERSION := 19

var _grush: Node
var _backend: RefCounted


func _init(grush: Node, backend: RefCounted) -> void:
	_grush = grush
	_backend = backend


## Studio で定めた実績（[param key] はその名前。英小文字・数字・`_`・`-` の 32 文字まで）を、このプレイヤーについて
## 解除する。値は `newly_unlocked`（この呼び出しで初めて解除したかの bool）と `achievement`（[method list] の要素と
## 同じ形。隠し実績でも `title` と `description` が入る）を持つ。
## [br]解除を受けるのは、プレイヤーがこのゲームをプレイしている間だけ。フィードでカードを眺めている間（閲覧中の
## プレビューの間と、プレイしてから閲覧へ戻った後を含む）は、解除済みの実績でも unavailable。起動した直後には呼ばず、
## プレイ中に条件を満たしたときに呼ぶ。
## [br]同じ実績は何度解除しても失敗にならない。初めて解除した呼び出しだけ `newly_unlocked` が true で、解除済みの
## 実績では false と初めて解除した時刻が返る。解除は 2 秒に 1 回より多く呼ぶと（続けて 5 回までは通る）rateLimited
## なので、解除済みかどうかをまとめて知りたいときは [method list] で読み、解除していない実績だけを、条件を満たした
## ときに送る。
## [br]初めて解除したとき、GameRush は解除のトースト（Studio で定めたタイトルと絵柄。ゲームからは渡せない）を出す。
## 埋め込みでは出ず、GameRush のアプリの一部では見えないことがある。解除の演出は GameRush のトーストだけに頼らず、
## `newly_unlocked` を見てゲームの中で出す。
## [br]ゲストは signInRequired、Studio で定めていないか無効にした key は achievementNotFound、形の合わない key は
## invalidParams、GameRush が解除を記録できないときは unavailable、ランタイムの版数が
## [constant ACHIEVEMENTS_PROTOCOL_VERSION] 未満のときと GameRush の外では unsupported。モックは
## [member GRushMock.achievements] に置いた実績だけを受け、トーストは出さない。
func unlock(key: String) -> Dictionary:
	var response := await _call("achievements.unlock", {"key": key})
	if not response["ok"]:
		return response
	var raw: Variant = response["value"]
	var newly_unlocked: Variant = raw.get("newlyUnlocked") if raw is Dictionary else null
	var achievement: Variant = achievement_of(raw.get("achievement")) if raw is Dictionary else null
	if not newly_unlocked is bool or achievement == null:
		return Result.failure(Result.CODE_INTERNAL, "GameRush returned an unreadable achievement result.")
	return Result.ok({"newly_unlocked": newly_unlocked, "achievement": achievement})


## Studio で定めた有効な実績を、Studio の並びの順で返す。値は Dictionary の Array で、それぞれ `key`・`title`・
## `description`・`icon`（絵柄の名前。`trophy`・`medal`・`star` など）・`hidden`・`unlocked`・`unlocked_at_ms`（初めて
## 解除した UNIX 時刻のミリ秒の int。解除していなければ null）を持つ。`title` と `description` はプレイヤーの表示言語で
## 選んだ文言。隠し実績（`hidden`）は、プレイヤーが解除するまで `title` も `description` も null。`description` は、
## 作者が説明を書いていないときも null。ゲストにも返り、どれも `unlocked` が false。フィードでカードを眺めている間も
## 読める。
## [br]5 秒に 1 回より多く呼ぶと（続けて 2 回までは通る）rateLimited、ランタイムの版数が
## [constant ACHIEVEMENTS_PROTOCOL_VERSION] 未満のときと GameRush の外では unsupported。モックは
## [member GRushMock.achievements] に置いた実績を返す。
func list() -> Dictionary:
	var response := await _call("achievements.list", {})
	if not response["ok"]:
		return response
	var raw: Variant = response["value"]
	if not (raw is Dictionary) or not (raw.get("achievements") is Array):
		return Result.failure(Result.CODE_INTERNAL, "GameRush returned an unreadable achievement result.")
	var achievements: Array = []
	for entry in raw["achievements"]:
		var achievement: Variant = achievement_of(entry)
		if achievement != null:
			achievements.append(achievement)
	return Result.ok(achievements)


func _call(method: String, params: Dictionary) -> Dictionary:
	if not _grush.is_available() or _grush.protocol_version() < ACHIEVEMENTS_PROTOCOL_VERSION:
		return Result.unsupported()
	var pending := Call.new()
	_backend.call_api(method, params, func(result: Dictionary) -> void: pending.resolve(result))
	return await pending.completed


## GameRush が返した実績を、[method list] と [method unlock] が返す形の Dictionary にする。`key`・`icon`・`unlocked` の
## 読めない実績は null。知らない `icon` は、GameRush が返した値のまま返す。返すのは下の項目だけで、GameRush がほかに
## 返す項目は読まない。
static func achievement_of(raw: Variant) -> Variant:
	if not raw is Dictionary:
		return null
	var key: Variant = raw.get("key")
	var icon: Variant = raw.get("icon")
	var unlocked: Variant = raw.get("unlocked")
	if not key is String or not icon is String or not unlocked is bool:
		return null
	var title: Variant = raw.get("title")
	var description: Variant = raw.get("description")
	var hidden: Variant = raw.get("hidden")
	var at: Variant = raw.get("unlockedAtMs")
	# JSON を通った数は float で届く。UNIX 時刻のミリ秒は float の整数の範囲に収まるので、丸めて int にする。
	var has_time: bool = (at is int or at is float) and not is_nan(float(at)) and not is_inf(float(at))
	return {
		"key": key,
		"title": title if title is String else null,
		"description": description if description is String else null,
		"icon": icon,
		"hidden": hidden is bool and hidden,
		"unlocked": unlocked,
		"unlocked_at_ms": int(roundf(at)) if has_time else null,
	}
