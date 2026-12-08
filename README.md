# GameRush SDK for Godot 4

GameRush の GameAPI を Godot 4 から呼ぶアドオン。ビルドの書き出し方は [対応エンジンと書き出しガイド](https://gamerush.jp/engines)。使い方の正（ランキング・公開プレイヤー状態・投稿が弾かれる条件とエラーコード・API トークン）は [SDK ガイド](https://gamerush.jp/sdk)。

> **非推奨**: この SDK は非推奨です。今ある API は引き続き動きますが、新しい機能は [JavaScript の SDK](https://github.com/gamerush-jp/grush-sdk-js) にだけ足します。

## 導入

[リリース](https://github.com/gamerush-jp/grush-sdk-godot/releases)から版（例: `v1.26.1`）を選んで取得し、`addons/grush_sdk/` をプロジェクトの `addons/` へコピーし、`Project > Project Settings > Plugins` で **GameRush SDK** を有効にする。有効化すると autoload シングルトン `GRush` が自動で登録される。

書き出しは Web。それ以外のプラットフォームでは自動的にモックへ落ちる。

## 使い方

```gdscript
var self_result: Dictionary = await GRush.player.get_self()
if self_result["ok"]:
    print(self_result["value"]["pseudo_id"])

var joined: Dictionary = await GRush.net.join("duel")
if joined["ok"]:
    var room: GRushRoom = joined["value"]
    room.message_received.connect(func(message: Dictionary) -> void: print(message["from"]))
    room.error_received.connect(func(error: Dictionary) -> void: push_warning(error["code"]))
    room.send(payload, GRush.CHANNEL_UNRELIABLE, GRush.EVERYONE)
```

部屋が1通を捨てると `error_received` が `{"code": String, "message": String}` で届く。`code` は `"messageTooLarge"`・`"rateLimited"`・`"badFrame"`・`"targetNotAllowed"`（下記の hub の部屋）で、ほかの値が届くこともある。部屋はつながったままで、続けて送れる。部屋が閉じるときは `closed` だけが届く。

### 作者かどうか

`get_self()` の値の `is_creator` は、遊んでいる人がこのゲームのオーナーか、承諾済みの共同制作者なら `true`。GameRush のサーバが決め、ゲームから変えられない。デバッグメニューのような、作者にだけ見せる表示の出し分けに使う。

```gdscript
var self_result: Dictionary = await GRush.player.get_self()
if self_result["ok"] and self_result["value"]["is_creator"]:
    debug_menu.show()
```

- **権限ではない。** ゲームは遊ぶ人のブラウザで動くので、書き換えれば作者でなくても `true` に見せられる。アイテムの付与やスコアのように守りたいことを、このフラグだけで許さない。課金のテストは、GameRush が作者かどうかを確かめるテスト購入（下記「作者のアイテム販売」）を使う
- ゲストは常に `false`
- 共同制作者を承諾したとき・外したときは、反映に最大 30 秒ほどかかる
- エディタのモックは既定で `true`。`GRushMock.is_creator = false` で作者でない人として試せる（`GRushMock.signed_in = false` では常に `false`）

### サインインを促す

`GRush.player.request_sign_in()` は、ゲストに GameRush のサインインのシートを出す。「サインインして続ける」のような、プレイヤーが押したボタンに応えて呼ぶ。

```gdscript
var self_result: Dictionary = await GRush.player.get_self()
if self_result["ok"] and self_result["value"]["is_guest"]:
    save_progress()
    var asked: Dictionary = await GRush.player.request_sign_in()
```

- 値の `status` は、シートを出したら `"opened"`（`PlayerApi.SIGN_IN_OPENED`）、サインイン済みならシートを出さずに `"alreadySignedIn"`（`SIGN_IN_ALREADY_SIGNED_IN`）で、どちらもすぐ返る。シートの答えは待たない
- **サインインできたかは結果では分からない。** プレイヤーがサインインすると GameRush はページを読み込み直し、ゲームは最初から起動し直す。次の起動で `get_self()` の `is_guest` を見る。読み込み直す前にセーブしておく
- ゲームのスライドが前面にないとき・プレイヤーが別の画面（閲覧など）を見ているとき・ほかのシートが出ているときは `unavailable`。プレイヤーがシートをサインインせずに閉じてから 3 分の間と、10 秒に 1 回より多く呼んだときは `rateLimited`
- シートを出せない面（埋め込みなど）・ランタイムの版数が 16 未満・GameRush の外では `unsupported`
- エディタのモックはシートを出さず、`GRushMock.signed_in` が `false` なら `"opened"`、`true` なら `"alreadySignedIn"` を返す

### サーバの時刻

`GRush.time.get_server_time()` は、端末の時計を進めても変わらない GameRush のサーバの時刻を読む。ログインボーナスや日替わりの判定に使う。

```gdscript
var now: Dictionary = await GRush.time.get_server_time()
if now["ok"] and is_new_day(last_bonus_at, now["value"]["server_time_ms"]):
    give_daily_bonus(now["value"]["server_time_ms"])
```

- 値の `server_time_ms` は UNIX 時刻のミリ秒の `int`。呼ぶたびにサーバへ問い合わせ、往復の時間の半分を足して返す。誤差は往復の時間の半分まで
- 読めなかったときに端末の時計で答えることはしない。サーバへ届かないときは `unavailable`、ランタイムの版数が 16 未満と GameRush の外では `unsupported`
- 2 秒に 1 回より多く呼ぶと（続けて 3 回までは通る）`rateLimited`。毎フレーム読むなら、読んだ値と `Time.get_ticks_msec()` の差を持って見積もる
- エディタのモックは端末の時計を返す

### 通知の予約

`GRush.notifications.schedule(key)`・`cancel(key)` は、GameRush の Studio で定めた通知（決まった文面と、送る時機）を、ゲームの中から予約・取り消す。送る時機は「遊んでから N 時間後」「翌日の H 時（プレイヤーの地域の時刻）」「ランキングの順位が変わったとき」から選び、文面は言語ごとに 60 文字まで書ける。

```gdscript
# スタミナを使い切ったら、回復する頃に知らせる（Studio で key "stamina"・「遊んでから 3 時間後」と定める）
var scheduled: Dictionary = await GRush.notifications.schedule("stamina")
# 回復を待たずに遊び直したら取り消す
var cancelled: Dictionary = await GRush.notifications.cancel("stamina")
```

- 値は `key` と `scheduled`（呼んだ後の状態の `bool`）を持つ
- 時間の契機は、そのゲームを最後に遊んだ時刻と `schedule` を呼んだ時刻の遅いほうから数える。`schedule` を呼ばなくても、遊んだ人には定めた通知が届く。`schedule` は起点を今に進め、`cancel` で取り消した通知を戻す
- `cancel` した通知は、次に `schedule` を呼ぶまでそのプレイヤーへ届かない
- 届くのは、サインインしていてアプリで通知を有効にしている、直近 14 日以内に遊んだプレイヤーだけ。同じゲームからは 1 人に 24 時間で 1 通まで。届いたかどうかはゲームには分からない
- ゲストは `signInRequired`、Studio で定めていない `key` は `notificationNotFound`、形の合わない `key`（英小文字・数字・`_`・`-` の 32 文字まで）は `invalidParams`、ランタイムの版数が 17 未満と GameRush の外では `unsupported`。2 秒に 1 回より多く呼ぶと（続けて 5 回までは通る）`rateLimited`
- エディタのモックは `GRushMock.notifications`（既定は空）に置いた `key` だけを受け、通知は送らない

### 実績

`GRush.achievements.unlock(key)`・`list()` は、GameRush の Studio で定めた実績（名前の `key`・言語ごとのタイトルと説明・絵柄）を、ゲームの中から解除し、一覧を読む。何をしたら解除かはゲームが決め、GameRush は誰がどの実績を解除したかを記録する。

```gdscript
# 最初のステージをクリアしたら解除する（Studio で key "first_clear" を定める）
var unlocked: Dictionary = await GRush.achievements.unlock("first_clear")
if unlocked["ok"] and unlocked["value"]["newly_unlocked"]:
    play_fanfare()

# 実績の画面を出す
var list: Dictionary = await GRush.achievements.list()
if list["ok"]:
    for item in list["value"]:
        draw_achievement(item["title"] if item["title"] != null else "???", item["icon"], item["unlocked"])
```

- `unlock` を受けるのは、プレイヤーがこのゲームをプレイしている間だけ。フィードでカードを眺めている間（閲覧中のプレビューの間と、プレイしてから閲覧へ戻った後を含む）は、解除済みの実績でも `unavailable`。起動した直後には呼ばず、プレイ中に条件を満たしたときに呼ぶ。`list` は、カードを眺めている間も読める
- `unlock` の値は `newly_unlocked`（`bool`）と `achievement` を持つ。同じ実績は何度解除しても失敗にならず、初めて解除した呼び出しだけ `newly_unlocked` が `true`。解除済みの実績では `newly_unlocked` が `false` で、初めて解除した時刻が返る
- 解除済みかどうかをまとめて知りたいときは `list` で読み、解除していない実績だけを、条件を満たしたときに `unlock` する。`unlock` を続けて呼べるのは 5 回までなので、解除済みの実績をまとめて送り直すと `rateLimited` になる
- 初めて解除したとき、GameRush は解除のトースト（Studio で定めたタイトルと絵柄）を出す。トーストの文言と絵柄はゲームから渡せない。埋め込みでは出ず、GameRush のアプリの一部では見えないことがある。解除の演出は GameRush のトーストだけに頼らず、`newly_unlocked` を見てゲームの中で出す
- `list` の値は、有効な実績を Studio の並びの順に並べた `Array`。実績は `key`・`title`・`description`・`icon`・`hidden`・`unlocked`・`unlocked_at_ms`（初めて解除した UNIX 時刻のミリ秒の `int`。解除していなければ `null`）を持つ `Dictionary`。`title` と `description` はプレイヤーの表示言語で選んだ文言
- 隠し実績（`hidden`）は、プレイヤーが解除するまで `title` も `description` も `null`。解除する前に題を見せたいゲームは、自分で文言を持つ。`description` は、作者が説明を書いていないときも `null`
- `icon` は GameRush が用意した絵柄の名前（`trophy`・`medal`・`star` など）。GameRush が返した文字列のまま入る
- ゲストは `list` を読めるが、どれも `unlocked` が `false` で、`unlock` は `signInRequired`
- `unlock` は、Studio で定めていないか無効にした `key` が `achievementNotFound`、形の合わない `key`（英小文字・数字・`_`・`-` の 32 文字まで）が `invalidParams`、プレイ中でない間と GameRush が解除を記録できないときが `unavailable`。2 秒に 1 回より多く呼ぶと（続けて 5 回までは通る）`rateLimited`。`list` は 5 秒に 1 回より多く呼ぶと（続けて 2 回までは通る）`rateLimited`
- ランタイムの版数が 19 未満と GameRush の外では、どちらも `unsupported`
- エディタのモックは `GRushMock.achievements`（既定は空）に置いた実績を返し、その `key` の解除だけを受ける。トーストは出さない（下の「エディタでの動作確認」）

### 部屋の定員と形

```gdscript
var joined: Dictionary = await GRush.net.join_with(
    {"mode": "arena", "max_peers": 12, "topology": "hub", "host_selection": "auto"}
)
if joined["ok"]:
    var room: GRushRoom = joined["value"]
    print(room.max_peers, room.topology)
```

`join_with` は `join` と同じく部屋へ入り、辞書で `mode`・`room_code`・`target_room_size` に加えて次を渡せる。どれも省略でき、値が合わなければ `invalidParams`。`join` と同じく、`room_code`・`target_room_size`・`max_peers`・`topology`・`host_selection` の `0` と空文字は省略と同じで、送らない。部屋の振り分けは同じ `mode` で同じ定員と形の部屋の中で行い、`room_code` を渡した join が作った部屋は、`room_code` を渡さない join の候補にならない（部屋の数が上限のときも）。

- `max_peers`: 部屋の定員で、1〜100 の整数。既定 8。`target_room_size` は 1〜定員
- `topology`: `"mesh"`（既定。全員が全員へ送る。定員 16 まで）か `"hub"`（ホストへ集める）
- `host_selection`: `"auto"` を渡すと、端末の性能と遅延で部屋がホストを選ぶ。渡さなければ最初に入った peer がホスト

hub の部屋の非ホストが送れるのは、ホスト宛てと全員宛て（ホスト宛てとして読まれる）だけ。ほかの宛先へ送ると `error_received` に `"targetNotAllowed"` が届き、その1通は捨てられる。部屋は非ホストの入力を 50ms ごとにまとめてホストへ渡し、ホストには1通ずつ `message_received` で届く。ホストは入力を受けている間は少なくとも 2 秒ごとに送る。送らないと止まったとみなされ、ホストが替わる。ホストは離席や点数でも替わることがあるので、`host_changed` を受けて状態を引き継ぐ。

送れる数は毎秒、定員 8 以下の mesh で 30 通、定員 9 以上の mesh と hub の非ホストで 20 通。hub のホストは人数に応じて増える。超えた分は `"rateLimited"` で捨てられる。

`max_peers`・`topology`・`host_selection` のどれかを渡したとき、古い GameRush（`protocol_version` 11 未満）では `unsupported`。定員と形を知らない古いアプリの GameRush は、それらを無視して 8 人の mesh の部屋へ入る（`target_room_size` が 9 以上なら `invalidParams`）。入った部屋の実際の定員と形は `room.max_peers` と `room.topology` で確かめる。`protocol_version` 11 未満では 8 と `"mesh"`。`room_code` で指定した部屋が違う定員か形で既にあるときは `invalidParams`。

### フレンドが居る部屋を優先する

```gdscript
var joined: Dictionary = await GRush.net.join_with({"mode": "arena", "prefer_friends": true})
```

`join_with` に `"prefer_friends": true` を渡すと、GameRush が相互フォローの相手が居る部屋を優先して選ぶ。同じ `mode` と定員と形の部屋の中から選ぶ。既定は `false`。相手の居る部屋が無いとき・ゲストのとき・プロフィールをゲームに見せない設定のとき・`room_code` か招待で入るときは、通常の振り分けで入り、失敗にはならない。誰が相手かはゲームへ返らない。`join_with` の結果にも `GRushRoom` にも相手の情報は無く、ゲームが見るのは部屋の peer だけ。`null` を含め `bool` でない値は `invalidParams`。フレンド優先を知らない古いアプリの GameRush では、通常の振り分けで入る。

### フレンドを部屋へ招く

```gdscript
# 部屋に入った後、「フレンドを招く」ボタンから
var invited: Dictionary = await GRush.net.invite()
if invited["ok"] and invited["value"]["status"] == "sent":
    show_toast("%d 人を招待しました" % invited["value"]["count"])

# 招待から開いたときは、起動パラメータに部屋が入っている
var launched: Dictionary = await GRush.launch.fetch()
if launched["ok"] and launched["value"]["invite"] != null:
    var invite: Dictionary = launched["value"]["invite"]
    var joined: Dictionary = await GRush.net.join(invite["mode"], invite["room_code"])
    # 招いた人が抜けた・満員・招待の期限（15 分）が切れたときは unavailable
```

`GRush.net.invite()` は引数を取らない。GameRush が相互フォローの相手を選ぶシートを出し、今入っている部屋へ招く。ゲームは部屋も相手も選べず、受け取るのは `{"status": "sent" か "cancelled", "count": int}` だけ。`"sent"` は1人以上へ送った、`"cancelled"` は送らずに閉じた（`count` は 0）。選べるのは部屋の空いた席の数と 30 人の小さいほうまで。シートを出している間もゲームは止まらず、部屋の相手との対戦は続く。シートを出せないときは、出さずにすぐ `"cancelled"` が返る。ゲームのスライドが前面にないとき・プレイヤーが別の画面（閲覧など）を見ているとき、送らずに閉じたスライドで閉じてから 60 秒の間がそう。

部屋に居なければ `unavailable`、ゲストなら `signInRequired`、5 秒に 1 回より多く呼ぶと `rateLimited`。シートを出せない面（埋め込みなど）と古い GameRush（`protocol_version` 13 未満）と GameRush の外では `unsupported`。GameRush が招待を送れなかったとき（GameRush のサーバの招待の上限・空いた席の不足・部屋を出たなど）は、シートの中に理由が出る。ゲームへエラーは返らず、閉じると `"cancelled"` が返る。

招かれた人が通知から開くと、そのゲームの `GRush.launch` の `invite` に `{"mode": String, "room_code": String}` が入る（ほかは `null`）。そのまま `join(mode, room_code)` に渡すと招いた人の部屋へ入る。招待の mode と部屋コードの `join` は招待の部屋にだけ入り、招いた人が部屋を出た・満員・招待の期限（15 分）が切れたときは、新しい部屋を作らずに `unavailable`。招待の部屋への join は `join_with` の `max_peers`・`topology` を見ず、部屋の定員と形で入る。招待で一度部屋に入った後の join（部屋の寿命や切断の後の入り直し）は招待の join にならず、部屋コードを渡した普通の join になる。別のゲームへスワイプしてから戻った後の join も同じ。

### 部屋の相手をフォローできるようにする

```gdscript
# プレイヤー一覧やリザルト画面の「フォロー」ボタンから。peer は GRush.net.room.peers() の1人
await GRush.net.open_peer_profile(peer["pseudo_id"])  # value は {"status": "closed"}
```

`GRush.net.open_peer_profile(pseudo_id)` に部屋の `peers()` の `pseudo_id` を渡すと、GameRush がその相手のプロフィールのシートを出し、プレイヤーはその場でフォローできる。シートは GameRush が描き、相手の名前・ハンドル・フォローの関係はゲームへ渡らない。開けるのは、今の部屋に居る相手と、最近 30 分以内に同じ部屋に居た相手（新しい順に 32 人まで）で、どちらもその相手と同じ部屋に揃ってから 60 分まで。部屋を出た後のリザルト画面からも開ける。結果はプレイヤーがシートを閉じると返り、いつも `{"status": "closed"}`。フォロー・ブロック・通報をしたか、相手のプロフィールを出せたか（相手がゲストか、プロフィールをゲームに見せない設定か）は返らない。シートを出している間もゲームは止まらない。シートを出せないときは、出さずにすぐ `"closed"` が返る。ゲームのスライドが前面にないとき・プレイヤーが別の画面（閲覧など）を見ているとき、シートを閉じた（時間切れと前面の替わりを含む）スライドで、閉じてから 15 秒の間がそう。

疑似 ID の形でない値は `invalidParams`、ゲストなら `signInRequired`、自分と、同じ部屋に居たことの無い相手と、同じ部屋に揃ってから 60 分を過ぎた相手は `unavailable`、3 秒に 1 回より多く呼ぶと（続けて 2 回までは通る）`rateLimited`。シートを出せない面（埋め込みなど）と、ランタイムの版数が `PEER_PROFILE_PROTOCOL_VERSION`（18）未満の GameRush と GameRush の外では `unsupported`。

すべての API は `{"ok": bool, "value": Variant, "code": String, "message": String}` を返し、例外を投げない（アナリティクスは `bool` を返す。下記）。GameRush の外で動かした場合は `ok` が `false`、`code` が `"unsupported"` になるだけで、ゲームは止まらない。

### 相手探し

```gdscript
await GRush.player_state.set_mine({"deck": "fire", "level": 12}, null, {"rating": 1520})
var found: Dictionary = await GRush.player_state.sample({"count": 5, "min_rating": 1400, "max_rating": 1600})
if found["ok"]:
    for rival in found["value"]:
        print(rival["pseudo_id"], rival["rating"], rival["payload"])
```

`sample` は同じゲームの他プレイヤーの公開状態をランダムに返す（`count` は 1〜20、既定 10）。自分と運営が伏せた状態は返らず、名前も返らない。`min_rating` と `max_rating` は一緒に渡し、範囲を渡すと `rating` の無い状態は返らない。`set_mine` の第3引数の `rating` は -1e9 より大きく 1e9 より小さい数値で、`null` で消し、渡さなければ今の値のまま。書かれていない `rating` は `null`。古い GameRush（`protocolVersion` 7 未満）では `sample` が `unsupported`、`set_mine` は `rating` を送らずに payload だけを書く。

### 公開プレイヤー状態の確認用の表示

```gdscript
func _ready() -> void:
    GRush.player_state.preview_received.connect(_on_preview)


func _on_preview(state: Dictionary) -> void:
    show_rival_card(state["payload"])
```

GameRush の確認用の表示で、公開プレイヤー状態がほかのプレイヤーにどう見えるかを描くよう頼まれたときに、`preview_received` が発火する。`state` は `get_mine` の値と同じ形（`pseudo_id`・`payload`・`revision`・`rating`・`updated_at`）。受け取ったら、ほかのプレイヤーの状態を見せるのと同じ画面で `payload` を描く。`pseudo_id` は本物の疑似 ID ではない決まった値で、`rating` は `null`。同じ状態は1回だけ届き、接続より先に届いた状態は接続した後に届く。JS の呼び出しの中ではなく `call_deferred` で後から配る。他プレイヤーの状態を見せるゲームは接続しておく。確認用の表示の外では発火しない。古い GameRush（`protocol_version` 10 未満）と GameRush の外でも発火せず、ほかの機能はそのまま使える。`GRush.use_backend` でバックエンドを差し替えても `GRush.player_state` は同じインスタンスのままで、接続は新しいバックエンドから受け続ける。

### 受信箱

```gdscript
await GRush.inbox.send(rival_pseudo_id, "battleResult", {"stage": 3, "win": true})
var inbox: Dictionary = await GRush.inbox.list({"unread_only": true})
if inbox["ok"]:
    for message in inbox["value"]["messages"]:
        print(message["from"], message["kind"], message["payload"])
```

同じゲームの疑似 ID 宛てに、小さい構造化メッセージ（非同期対戦の結果の通知など）を送る。ゲストも送受信できる。**payload で文章や画像は送れない。** payload は辞書で、文字列の値とキーは識別子（`^[A-Za-z0-9_.:-]{1,32}$`）だけ、ほかは数値・真偽値・null。入れ子は最上位を 1 段目として 4 段まで、値は合計 64 個まで、JSON にして 1KB まで。`kind` は `^[A-Za-z0-9._:-]{1,32}$`。合わなければ `invalidParams`。利用者どうしの文章や画像のやりとりには使わない。

`list` の value は `{"messages", "unread_count", "next_cursor"}` で、新しい順（`limit` は 1〜50、既定 20）。続きは `next_cursor` を `cursor` に渡す。`mark_read` / `remove` は 1 回 50 件まで。同じゲームの疑似 ID でない宛先は `invalidParams`、送りすぎ（毎時・毎日の上限）は `rateLimited` で、時間が経てば回復する。`report(message_id)` は GameRush が確認を出し、承諾されたら `true`。通報すると送り手をブロックし、その相手のメッセージと出品は見えなくなる。ゲストは `signInRequired`。古い GameRush（`protocolVersion` 7 未満）ではどれも `unsupported`。

### 交換所

```gdscript
# 1. 出すアイテムをセーブで仮置きにし、2. operation_id と一緒に保存してから出品する。
var created: Dictionary = await GRush.trade.create(
    {"item": "sword", "count": 1}, {"item": "gem", "count": 3}, save["escrow_operation_id"],
    {"offer_key": "sword", "want_key": "gem"}
)

# 4. 終わった取引をセーブへ反映し、保存してから ack する。5. 取引 ID で二度反映しない。
var mine: Dictionary = await GRush.trade.mine()
```

プレイヤーがアイテムを出品し、同じゲームの別のプレイヤーが `accept(trade_id, give)` で受ける。ゲストも出品・受諾できる。GameRush はアイテムの正当性を確かめず、交換が片方だけ成立しないことと、終わった取引を取りこぼさないことだけを保証する。

取りこぼさないために、次の順で使う。

1. 出品の前に、出すアイテムを手元のセーブで仮置き（使えない状態）にする
2. `operation_id`（`^[A-Za-z0-9._:-]{1,64}$`）をセーブに保存してから `create` する
3. 応答が失われたら、同じ `operation_id` で呼び直す。同じ `operation_id` の再送は、中身によらず先に作った出品を返す
4. `mine()` の `pending` をセーブに反映し、セーブを永続化してから `ack` する（`ack` に渡せる id は 1 回 50 件まで）
5. 反映済みの取引 ID をセーブに持ち、同じ取引を二度反映しない

`pending` の `action` は `receiveGive`（出品者が `give` を受け取る）・`returnOffer`（出品者が `offer` を戻す。取り下げ・期限切れ・運営の非表示）・`receiveOffer`（受けた側が `offer` を受け取る）。知らない値は反映せず、ack もしない。

受付中の出品が 10 件あるときの `create` は `invalidParams` で、待っても直らない（取り下げるか、成立・期限切れを待つ）。毎日 30 件の出品と毎時 30 件の受諾の上限は `rateLimited` で、時間が経てば回復する。

**offer・want・give で文章や画像は送れない。** 形は受信箱の payload と同じで、大きさは JSON にして offer 2KB・want 1KB・give 2KB まで。利用者どうしの文章や画像のやりとりには使わない。

`accept` は先に取られた・期限切れ・取り下げ・見えない出品をエラーにせず、`outcome`（`matched` / `taken` / `expired` / `cancelled` / `notFound`）で返す。`trade` は `matched` のときだけ入る。同じ取引への再送は `matched`。`create` の options の `to` に疑似 ID を渡すと指名の出品になり、`expires_in_sec` は 600〜604800（既定 3 日）。受付中の出品は 1 人 10 件まで。`list` は他人の公開の出品と自分宛ての指名の出品のうち、受付中のもの（新しい順）。`report(trade_id)` は GameRush が確認を出し、承諾されたら `true`。通報すると出品者をブロックする。古い GameRush（`protocolVersion` 7 未満）ではどれも `unsupported`。

### 作者のアイテム販売

```gdscript
func _ready() -> void:
    _receive_items()  # 起動時に、届いたアイテムを受け取る

func _receive_items() -> void:
    while true:  # pending は1回に 100 件まで。ack したら残りをもう一度読む
        var pending: Dictionary = await GRush.shop.pending()
        if not pending["ok"] or pending["value"].is_empty():
            return
        for grant in pending["value"]:
            apply_item(grant["id"], grant["sku"])  # 付与の id で二度反映しない
        save_game()  # セーブを永続化してから ack する
        var acked: Dictionary = await GRush.shop.ack(
            pending["value"].map(func(grant: Dictionary) -> String: return grant["id"])
        )
        if not acked["ok"]:
            return

func _buy(sku: String) -> void:
    save_game()  # 買う前に保存する
    var bought: Dictionary = await GRush.shop.purchase(sku)
    if bought["ok"] and bought["value"] == GRush.ShopApi.PURCHASE_PURCHASED:
        _receive_items()  # 買い終えると pending に入る

# 多連（作者が多連を足した抽選だけ）。商品の "multi" が回数と価格。
func _buy_multi(sku: String) -> void:
    save_game()
    var bought: Dictionary = await GRush.shop.purchase_multi(sku)
    if bought["ok"] and bought["value"]["status"] == GRush.ShopApi.PURCHASE_PURCHASED:
        show_draws(bought["value"]["draws"])  # {"sku", "drawn_sku", "fallback"} の配列。演出に使う
        _receive_items()  # 引いた回数ぶんの付与が pending に入る
```

作者が GameRush の Studio か API キーで登録した商品（sku・商品名・価格・種類）を、プレイヤーが買う。ゲームは `products()` で商品を読み、value は `{"enabled": bool, "products": Array}`、商品は `{"sku", "name", "price_jpy", "type"}`。`price_jpy`（税込みの円）は作者が付けられる価格のどれかで、`GRush.ShopApi.Price`（`YEN_100`・`YEN_120`・`YEN_300`・`YEN_500`・`YEN_1000`・`YEN_2000`・`YEN_3000`・`YEN_5000`。値は円の額）と、その値を並べた `GRush.ShopApi.PRICES` で読める。販売が止まっているときは `enabled` が `false` で一覧は空。

商品の種類（`type`）は 3 つ。種類を返さない古い GameRush の商品は `"permanent"`。この SDK が知らない種類は文字列のまま入る。

| `type` | 定数 | 買える回数 | `owned()` |
|---|---|---|---|
| `"permanent"`（買い切り） | `GRush.ShopApi.ITEM_TYPE_PERMANENT` | 同じプレイヤーは、返金されない限り 1 回だけ | 入る |
| `"consumable"`（消費） | `GRush.ShopApi.ITEM_TYPE_CONSUMABLE` | 同じプレイヤーが何度でも | 入らない |
| `"lottery"`（抽選） | `GRush.ShopApi.ITEM_TYPE_LOTTERY` | 同じプレイヤーが何度でも。買うたびに、同じゲームの買い切りか消費のアイテムを 1 つ確率で引いて渡す | 抽選そのものは入らない。当たった買い切りのアイテムは入る |

**消費のアイテムを、ゲーム内通貨（ほかのアイテムや機能と交換する対価）として使うことと、抽選（ガチャなど、偶然で中身が決まる仕組み）に使わせることはできない。** 販売に関する取り決めで禁じている。抽選の商品（`"lottery"`）を作れるかも、販売に関する取り決めに従う。

抽選の商品は、さらに中身と確率の `"odds"`（`{"sku", "name", "percent"}` の配列。`percent` は小数第 2 位までの float で合計 100）と、持っている買い切りのアイテムが当たったときの扱いの `"duplicate_policy"` を持つ。`GRush.ShopApi.DUPLICATE_POLICY_FALLBACK`（`"fallback"`）は代わりに `"fallback"`（`{"sku", "name"}`。消費のアイテム）を渡し、`GRush.ShopApi.DUPLICATE_POLICY_STACK`（`"stack"`）は当たったアイテムをもう 1 つ渡して `owned()` の `"count"` を増やす（`"fallback"` は `null`）。抽選を返すのは `protocol_version` が `GRush.ShopApi.LOTTERY_PROTOCOL_VERSION`（15）以上の GameRush だけ。

`purchase(sku)` の value は `"purchased"`（買い終え、付与が `pending()` に入った。iOS のアプリと、作者のテスト購入）・`"pending"`（支払いの確認や保護者の承認の待ち。済むと `pending()` に入る。iOS のアプリ）・`"cancelled"`（プレイヤーがやめた。Web で呼んだとき）・`"alreadyOwned"`（同じ買い切りの商品をもう持っている。消費と抽選のアイテムでは返らない）。定数は `GRush.ShopApi.PURCHASE_*`。`GRush.ShopApi.PURCHASE_REDIRECTING`（`"redirecting"`）は非推奨で、GameRush は返さない。この SDK が知らない値も文字列のまま返る。

渡したアイテムも知りたいときは `purchase_detail(sku)` を使う。value は `{"status", "sku", "drawn_sku", "fallback"}` で、`"status"` は `purchase` の value と同じ。`"sku"` は渡したアイテムで、`"purchased"` のときだけ、GameRush が付与を知らせたら入る（`protocol_version` 15 以上）。ほかは `""`。抽選では、当たったアイテムが `"drawn_sku"` に入り、持っている買い切りが当たって代わりを渡したときは `"fallback"` が `true` で `"sku"` が代わりのアイテム。抽選でなければ `"drawn_sku"` は `""`、`"fallback"` は `false`。どれも届いたアイテムを見せる演出に使い、セーブへの反映は `pending()` の付与で行う。**`purchase` を呼ぶ前にセーブしておく。** プレイヤーの答えを待つので、返るまで長くかかることがある。sku が `^[a-z0-9][a-z0-9_.-]{0,63}$` に合わなければ送らずに `invalidParams`。iOS のアプリのゲストは `signInRequired`。

**多連（1 回の購入でまとめて引く買い方）は、作者が多連を足した抽選だけが持つ。** その抽選は `products()` で `"multi"`（`{"count", "price_jpy"}`。`"count"` は 1 回の購入で引く回数で 2〜11、`"price_jpy"` は多連の 1 回の購入の税込みの価格。多連の無い抽選では `null`）を持ち、`purchase_multi(sku)` で買う。value は `{"status", "draws"}` で、`"status"` は `"purchased"`・`"pending"`・`"cancelled"`（意味は `purchase` と同じ。`"alreadyOwned"` は返らない）。`"draws"` は引いた結果（`{"sku", "drawn_sku", "fallback"}` の配列。引いた順で、`"sku"` は渡したアイテム、`"drawn_sku"` は当たったアイテム、`"fallback"` は持っている買い切りが当たって代わりを渡したか）で、`"purchased"` のときだけ、GameRush が全件を知らせたら入る。ほかは空の配列。入らないこともあるので、当たったアイテムを見せる演出に使い、セーブへの反映は `pending()` の付与で行う。1 回の多連の購入は、引いた回数ぶんの付与を `pending()` に入れる（付与の id は 1 回ごとに別）。多連の無い抽選と、抽選でない商品に呼ぶと `unavailable`。買える面と、sku の形・ゲストの扱いは `purchase` と同じ。`protocol_version` が `GRush.ShopApi.MULTI_PROTOCOL_VERSION`（20）以上の GameRush で使え、それより古い GameRush では `unsupported`。

買ったアイテムは付与として届き、`ack` するまで `pending()` に残る。`ack` は「ゲームへ届けた」ことを表す。消費のアイテムは買うたびに付与が 1 件ずつ届く。

1. 起動時と、`purchase` が `"purchased"` を返したときに `pending()` を読む。value は `{"id", "sku", "created_at", "count"}` の配列（`"count"` はいつも 1）で、1回に最大 100 件
2. 付与をセーブに反映し、セーブを永続化してから `ack(ids)` する（1 回 1〜100 件の UUID。合わなければ送らずに `invalidParams`。value は記録した件数）。ack したら、残りがあればもう一度 `pending()` を読む
3. 反映した付与の id をセーブに持ち、同じ付与を二度反映しない。消費のアイテムは `owned()` で組み直せないので、買い切りのアイテムよりも大事。保存の前に ack すると、保存に失敗したときに買ったアイテムが失われる

`pending_received` は非推奨。GameRush はこの合図を送らず、接続しても発火しない（失敗にはならない）。`owned()` は ack 済みを含む買い切りのアイテムを、アイテムごとに 1 件（`{"id", "sku", "created_at", "acked", "count"}`）で、セーブを失ったときに持ち物を戻すのに使う。`"count"` は持っている数で、抽選の `"stack"` で同じアイテムがまた当たると増え、`"id"`・`"created_at"`・`"acked"` はそのアイテムの最初の付与のもの。数を返さない古い GameRush では 1。返金された付与と、消費のアイテムの付与は入らない。

購入できるのは iOS のアプリ。Web の GameRush では `products`・`pending`・`ack`・`owned` が使え、アプリで買ったアイテムも同じアカウントなら受け取れる。Web で `purchase` を呼ぶと、GameRush はアイテムを iPhone・iPad のアプリで買えることと App Store へのリンクを出し、`"cancelled"` を返す（サインインしていないプレイヤーにも出す）。Android のアプリと LINE では `purchase` が `unsupported`、`products` は `enabled` が `false` の空の一覧で、`pending`・`ack`・`owned` も `unsupported`。iOS のアプリでは App Store のアプリ内課金で買い、価格が `GRush.ShopApi.PRICES` のどれかの商品だけが `products()` に出る。ゲームの中でのアイテムの使用は改ざんを防げない。GameRush が保証するのは、払った人にアイテムが届くことまで。古い GameRush（`protocol_version` 12 未満）ではどれも `unsupported`。

### 共有

```gdscript
if await GRush.share.is_available():
    var shared: Dictionary = await GRush.share.share_screen("ステージ3をクリア")
```

GameRush の確認シートが出て、プレイヤーが送り先を押したときに共有が開く。`value` は `{"status": "opened"}` か `{"status": "cancelled"}` だけ。`share` の画像は PNG にして base64 で渡す。`share_screen` はゲームの canvas のスクショを送る。自前の画像を送るなら `share(text, image)`（`Image`）。共有は 5 秒に 1 回までなので、1 回のボタン操作で呼ぶのはどちらか一方にする。共有したことを条件に報酬を出さない。本文は 100 文字までで、URL と @メンションを含むと `invalidParams`。古い GameRush（`protocol_version` 3 未満）では `unsupported`。

#### 起動パラメータを添える

```gdscript
var shared: Dictionary = await GRush.share.share_screen("ステージ3に挑戦", {"stage": "3"})
if not shared["ok"] and shared["code"] == "unsupported":
    shared = await GRush.share.share_screen("ステージ3に挑戦")
```

`share(text, image, launch_params)` と `share_screen(text, launch_params)` は、共有リンクに `?gp.stage=3` のように起動パラメータを載せる。リンクを開いた人のゲームでは `GRush.launch` に渡る（下の「起動パラメータ」）。キーと値は String で、制限は「起動パラメータ」と同じ。1つでも合わなければ共有を開かずに `invalidParams`。空の Dictionary は渡さないときと同じ。古い GameRush（`protocol_version` 9 未満）では、共有を開かずに `unsupported` を返すので、起動パラメータを外して呼び直せば共有できる。**リンクは誰にでも見え、そのまま転送される。** プレイヤーを識別できる値（招待コードなど）を入れない。受け取る側のゲームは値を信用せず、確かめてから使う。

### 表示言語

```gdscript
GRush.locale.changed.connect(func(next: Dictionary) -> void: print(next["locale"]))
var fetched: Dictionary = await GRush.locale.fetch()
if fetched["ok"]:
    print(fetched["value"]["locale"])
```

GameRush 本体の表示言語を読む。`value` は `{"locale": "ja-JP", "source": "user", "languages": PackedStringArray}`。`source` は `"user"`（プレイヤーが選んだ）・`"system"`（アプリの端末設定）・`"device"`（ブラウザの言語）で、今後増えても動くように書く。`GRush.locale.current()` は取得済みなら同じ Dictionary、まだなら `null` を返す。表示言語が決まったとき・変わったときに `changed` が発火する（JS の呼び出しの中ではなく `call_deferred` で後から配るので、取得の途中の変更を取りこぼさないよう `fetch` より先に接続する）。古い GameRush（`protocol_version` 4 未満）では `fetch` が `unsupported`、`current` が `null`。`source` は必ず入り、GameRush が渡さなければ `"device"`。`languages` は空にならず、GameRush が空の一覧を渡せば `[locale]`。`GRush.use_backend` でバックエンドを差し替えても `GRush.locale` は同じインスタンスのままで、`changed` への接続は新しいバックエンドの通知を受け続ける。

### 起動パラメータ

```gdscript
var launched: Dictionary = await GRush.launch.fetch()
if launched["ok"]:
    var item: String = launched["value"]["params"].get("item", "")
    if item != "" and owns_item(item):
        open_item(item)
```

GameRush の URL に `gp.` を付けて載せたキーと値を読む。ゲームのページの URL が `/g/<コード>?gp.item=sword&gp.stage=3` なら `value` は `{"params": {"item": "sword", "stage": "3"}, "invite": null}`（キーも値も `String`）。`invite` は招待から開いたときの部屋（上の「フレンドを部屋へ招く」）。シェアしたリンクから特定のアイテムやステージへ飛ばすのに使う。

**値を信用しない。** リンクは誰でも作れる。アイテムが存在するか・プレイヤーが持っているか・ステージが解放済みかをゲームの側で確かめ、確かめられなければ無視する。

キーは英数字と `_-` で 32 文字まで（`__proto__` は使えない）、値は英数字と `._~:,-` で 128 文字まで（空も可）、8 個まで。形の合わない項目と、2回書かれたキーは GameRush が落とし、8 個を超えたら全部落とす。渡るのは、プレイヤーが最初に開いたスライドのゲームだけで、別のゲームへスワイプして戻ったときは `params` が空。フィードではページを読み直すと空になるが、単体表示や埋め込みでは読み直すと同じ値がまた渡ることがあるので、何度渡っても困らないように書く。`fetch` は GameRush から届くまで待ち、`GRush.launch.current()` は届く前なら `null`。古い GameRush（`protocol_version` 8 未満）と GameRush の外では `fetch` が `unsupported`、`current` が `null`。GameRush のアプリ側が古くて答えられないときは、`unsupported` ではなく空の `params` が返る。

### アナリティクス

```gdscript
GRush.analytics.log_onboarding_step(1, "tutorial_start")
GRush.analytics.log_funnel_step("shop", "visit-1", 2, "item_selected", {"tab": "weapons"})
GRush.analytics.log_custom_event("boss_defeated", 1, {"stage": "3"})
GRush.analytics.log_economy_event(
	GRush.AnalyticsApi.FLOW_SINK, "coin", 50, 120, GRush.AnalyticsApi.TRANSACTION_SHOP, "sword"
)
```

作者のアナリティクスへ、オンボーディングとファネルのステップ・カスタムイベント・通貨の入手と消費を送る。

- **ほかの API と違い、どれも同期で `bool` を返す。** `await` せずにどこからでも呼べる。`true` は GameRush へ渡したことで、保存されたことではない
- 形が不正なとき（下の制限）は `false`。古い GameRush（`protocol_version` 6 未満）と GameRush の外では `false`。`GRush.analytics.is_available()` は GameRush の中で送れるかを返す（エディタと Web 以外の書き出しではモックが `true` を返す）
- `step` は 1〜100。`value` は省略で 1、絶対値 1e9 まで。`amount` は正の値で 1e12 まで、`ending_balance`（その後の残高）は絶対値 1e15 まで
- `flow_type` は `"source"`（入手）か `"sink"`（消費）。`transaction_type` の標準の値は `TRANSACTION_*` の定数（`TimedReward`・`Onboarding`・`Shop`・`Gameplay`・`ContextualPurchase`）で、ほかの値も受ける
- イベント名・ファネル名・`funnel_session_id` は英数字と `._:-` で 64 文字まで、通貨と `transaction_type` は 32 文字まで。`funnel_session_id`・`step_name`・`item_sku` は空文字で省略できる
- `step_name`・`item_sku`・`fields` の値は1行のテキストに直してから受ける。改行・制御文字・双方向の上書きと isolate は空白に直し、前後の空白を落としてから 40 文字まで数える。直した結果が空（空白や見えない文字だけ）の `step_name` と `item_sku` は省略と同じに扱い、`fields` の値は拒む。`fields` は String から String への Dictionary で3つまで（値が StringName などの String 以外なら拒む）、キーは英数字と `_` で 32 文字まで
- オンボーディングとファネルの同じステップは、1セッションで最初の1回だけが残る。セッションはページを読み直しても続く。同じファネルを何度も通るなら、通るたびに別の `funnel_session_id` を渡す
- 名前・値・`fields` に、プレイヤーを識別できる情報を入れない
- GameRush の中でも、ゲームが前面に出るまでの分は溜めてから送る。溜められるのは 30 件までで、超えた分は `false`
- `true` を返しても、次の分は保存されない
  - 前面に出た後に GameRush 本体が掛ける上限を超えた分。本体は 500ms に1件、まとめて最大 30 件まで受け、送る前の列は合計 200 件まで
  - セッションあたりの保存の上限を超えた分。オンボーディングを含むファネルのステップ 200 件・カスタムイベント 500 件・エコノミー 500 件
  - 送れなかった分（送り直さない）

## エディタでの動作確認

エディタ、Web 以外の書き出し、手元のサーバ（`localhost`・`127.0.0.1`・`[::1]`）や `file://` で開いた Web 書き出しでは、`grush_backend_mock.gd` が使われる。`GRushMock` の static 変数で挙動を切り替える。

```gdscript
GRushMock.signed_in = true
GRushMock.display_name = "Editor Player"
GRushMock.grant_profile_consent = false
GRushMock.is_creator = false
GRushMock.unreliable_drop_rate = 0.1
GRushMock.share_status = "cancelled"

var opponent := GRush.mock_add_peer("Sparring Partner")
opponent.received.connect(func(message: Dictionary) -> void: opponent.send(reply))
```

`GRush.mock_add_peer` で作った相手は同じプロセス内の2人目の peer として部屋に入り、送受信が実際に往復する。部屋が埋まっていれば `null` を返す。モックの部屋の定員は、部屋の定員（`join_with` の `max_peers`、既定 8）と `GRushMock.max_peers`（既定 100）の小さいほう。満員を試すときは `GRushMock.max_peers` を下げる。

モックの `GRush.net.join` と `join_with` は GameRush と同じく、`mode`（英数字と `._:-` の1〜32文字）か `room_code`（英数字の4〜12文字）の形が違うとき、`max_peers` が 1〜100 の整数でないとき、`topology` が `"mesh"` でも `"hub"` でもないとき、mesh の `max_peers` が 16 を超えるとき、`target_room_size` が 1〜定員でないとき（`join` の 0 は未指定）は `invalidParams` で失敗する。部屋が埋まっていれば `unavailable` で失敗する。モックの部屋は、無人のときに入った `join` の定員と形を覚え、`add_peer` の相手だけがいる部屋は次の `join` の定員と形を受ける。覚えた定員か形と違う `join` は、`room_code` が今の部屋の部屋コードなら `invalidParams`、ほかの部屋コードか `room_code` を渡していなければ `add_peer` の相手を外して新しい部屋で始める。hub の部屋では GameRush と同じく、非ホストの全員宛てはホストにだけ届き、ホスト以外の宛先は捨てる（自分が送った分は `error_received` に `"targetNotAllowed"` が届く）。ホストは最も小さい index の peer で、`host_selection` は使わない。`prefer_friends` は `bool` かだけを確かめ、通常の振り分けで入る。入力を束ねる・送信の数を数える・ホストが止まったとみなすことはしない。

モックの部屋は1つなので、`room_code` を渡さない `join` は次のように働く。今の部屋が `room_code` を渡した `join` で作った部屋のとき（GameRush の自動の振り分けは、部屋コードで作った部屋を空きがあっても選ばない）と、今の部屋の人数が `target_room_size`（モックの部屋の定員のほうが小さければその定員）以上のときは、`GRush.mock_add_peer` で作った相手を外して `MOCKROOM2`、`MOCKROOM3` … の新しい部屋で始める。それ以外は今の部屋へ入る。定員と形が同じなら、違う `room_code` の `join` も今の部屋へ入り、`GRush.mock_add_peer` の相手も残る（GameRush では、違う部屋コードの部屋は相手の居ない別の部屋）。今の部屋と違う `room_code` で入った部屋は、`room_code` で作った部屋として扱う。外された相手の `send` はどこへも届かない。部屋数の上限は無いので、GameRush で新しい部屋を作れないときの振り分けは再現しない。

`GRush.mock_raise_room_error(code, message)` は、自分がいる部屋に `error_received` を届ける（次のフレーム以降に届き、部屋は閉じない）。部屋にいなければ `false` を返す。

表示言語のモックは `GRushMock.locale`（例 `"en-US"`、`source` は `"user"`）を返し、空なら `OS.get_locale()` を BCP47 に直して `source: "device"` で返す。モックは `changed` を発火しない。

確認用の表示のモックは `GRushMockPlayerStates.preview(pseudo_id, payload, revision = 1, rating = null)` で起こす。渡した値を持つ状態が後のフレームで `preview_received` に届き、`updated_at` は呼んだ時刻。GameRush が渡す `pseudo_id` は決まった値で `rating` は `null` なので、描き分けを試すときだけ変える。呼ぶたびに1回だけ届き、接続が無いうちに呼んだ分は、最後に呼んだ分だけが接続した後に届く。`pseudo_id` が空、`revision` が負、`rating` が有限の数値でも `null` でもないときは何もしない。`GRushMockPlayerStates.reset()` で、まだ届いていない分を捨てる。

```gdscript
GRushMockPlayerStates.preview("mock-rival-1", {"deck": "fire", "level": 12})
```

起動パラメータのモックは `GRushMock.launch_params`（既定 `{}`。例 `GRushMock.launch_params = {"item": "sword"}`）をそのまま返す。GameRush の制限では確かめない。

招待のモックはシートを出さず、偽のフレンドへ送ったことにする。`GRush.net.invite()` は、部屋に居なければ `unavailable`、`GRushMock.signed_in = false` なら `signInRequired` を返し、ほかは `GRushMock.invite_count`（既定 1）人へ送ったことにして `"sent"` を返す。人数は部屋の空いた席の数と 30 の小さいほうまでに絞り、0 になれば `"cancelled"`。`GRushMock.invite_status = "cancelled"` で送らずに閉じたことにする。招待から開いたときを試すには、`GRushMock.launch_invite = {"mode": "duel", "room_code": "ABCD23"}` を入れる。`GRush.launch` の `invite` に載り、形が join の規則に合わなければ `null` になる（既定 `null`）。モックは招待の join を再現しない。`launch_invite` の部屋へ join すると、GameRush と違い、招いた人の居ない新しい部屋になる。

部屋の相手のプロフィールのモックはシートを出さない。`GRush.net.open_peer_profile()` は、空の疑似 ID なら `invalidParams`、`GRushMock.signed_in = false` なら `signInRequired`、ゲームと同じ部屋に居たことの無い相手（`GRush.mock_add_peer` の相手のうち、ゲームが部屋に居る間に居なかった相手）と自分なら `unavailable` を返し、ほかは `{"status": "closed"}` を返す。モックは同じ部屋に居た相手を覚え続け、GameRush のような時間（30 分と 60 分）と 32 人の区切りを持たない。モックの相手の疑似 ID（`mock-peer-1` など）は GameRush の疑似 ID の形ではないので、GameRush ではそのまま通らない。

共有のモックは確認シートを出さず、`GRushMock.share_status`（既定 `"opened"`）を返す。`GRushMock.share_available = false` で共有できない環境を試せる。起動パラメータは GameRush と同じ制限で確かめ、合わなければ `invalidParams`。本文と画像の検査はしない。

アナリティクスのモックは、GameRush と同じ検査をして、通ったイベントを1件ずつ出力し、直近の 200 件を `GRushMock.analytics_events`（GameRush へ渡すのと同じ形の Dictionary の配列）に持つ。弾いたイベントは、GameRush と同じく理由ごとに1回だけ警告する。前面に出るまでの 30 件の溜め・本体の上限・同じステップを最初の1回だけ残す扱い・セッションあたりの上限は再現しないので、モックでは `true` の分がすべて記録に残る。どこへも送らない。モックが名乗る `protocol_version` は 13。モックを使うのは Web 以外の書き出しとエディタだけで、Web の書き出しを GameRush の外で開いたときは、どの呼び出しも `false` になる。

相手探し・受信箱・交換所のモックは、`GRushMock.RIVALS` の 3 人の相手を持つ。相手はそれぞれ rating 付きの公開プレイヤー状態を持ち、届いたメッセージを同じ kind と payload で送り返す。はじめと `GRushMockInbox.reset()` / `GRushMockTrades.reset()` の後は、最初の相手からのメッセージ1通と、相手の受付中の出品を2件持つ。payload・offer・want・give の形、`operation_id` での冪等、受付中の出品の上限、受諾の `outcome`、`pending` と ack は GameRush と同じ規則で動く（バイト数は Godot の `JSON.stringify` で数えるので、`3.0` のような小数点の付く数値を GameRush より多く数えることがある）。通報を承諾すると（`GRushMock.confirm_inbox_report` / `confirm_trade_report`、既定 `true`）相手をブロックし、その相手のメッセージと出品は見えなくなる。プレイヤー状態の通報は伏せていない状態にだけ届き、確認の答えを `GRushMock.confirm_player_state_report`（既定 `true`）で決める。

```gdscript
GRushMockInbox.receive(GRushMock.RIVALS[0], "battleResult", {"stage": 3, "win": false})
var listing = GRushMockTrades.offer(GRushMock.RIVALS[1], {"item": "bow"}, {"item": "gem"}, {"to_self": true})
GRushMockTrades.accept(my_trade_id, {"item": "gem"})  # 相手が受けて、自分の pending に receiveGive が載る
GRushMockTrades.expire(listing["id"])
GRushMockPlayerStates.define("custom-rival", {"level": 3}, false, 1300)
```

アイテム販売のモックは `GRushMockShop.products`（`{"sku", "name", "price_jpy", "type"}` の配列。既定は買い切りの `starter_pack`（120 円）と `remove_ads`（500 円））を売る。`price_jpy` は `GRush.ShopApi.Price` の値（例: `GRush.ShopApi.Price.YEN_120`）で書き、ほかの価格の商品は警告を出して売らない（`products` に出ず、`purchase` は `invalidParams`）。`type` は `"permanent"`・`"consumable"`・`"lottery"`（抽選。下記）で、省くと `"permanent"`。`purchase` は iOS のアプリと同じく、その場で付与を `pending` に積んで `"purchased"` を返す。持っている買い切りの商品は `"alreadyOwned"`。消費の商品は何度でも買え、そのたびに付与を積み、`owned()` には入らない。売っていない sku は `invalidParams`、ゲスト（`GRushMock.signed_in = false`）は `signInRequired`。`GRushMockShop.purchase_status`（既定 `"purchased"`）を `"cancelled"` にするとやめたときを、`"pending"` にすると承認の待ち（付与を積まない）を、`GRushMockShop.purchase_available = false` で Android のアプリと LINE（`purchase` が `unsupported`、`products` が空）を試せる。非推奨の `"redirecting"` にすると、付与を積んで `"redirecting"` を返し、後のフレームで `pending_received` を起こす（GameRush はどちらもしない）。`GRushMockShop.grant(sku)` は購入を通さずに付与を積み、`pending_received` は起こさない（別の端末で買った分が届くのを試す。抽選の sku では、購入と同じく引いた当たりを積む）。付与はプロセスの中だけに持ち、`GRushMockShop.reset()` で消える。

抽選は `"type": "lottery"` の商品で、GameRush の Studio で登録するときと同じく、中身と確率を `"odds"`（`{"sku", "weight_bp"}` の配列。`weight_bp` はベーシスポイントで 1 = 0.01%、合計 10000、2〜30 件の別々の sku）、かぶりの扱いを `"duplicate_policy"`（`"fallback"` か `"stack"`）、`"fallback"` のときの代わりを `"fallback_sku"` で書く。中身と `"fallback_sku"` は `GRushMockShop.products` のほかの商品で、中身は買い切りか消費、`"fallback_sku"` は消費の商品。合わない抽選は警告を出して売らない。`products()` は GameRush と同じく `"odds"` を名前と `"percent"` で返す。`purchase` は確率どおりに 1 つを引いて付与し、`"purchased"` のときは `purchase_detail` で `"sku"`・`"drawn_sku"`・`"fallback"` を読める。`GRushMockShop.lottery_draw` に中身の sku を入れると、確率によらずそれを当てる（かぶりの扱いを試すとき。`""` で確率どおり）。

多連は、抽選の商品に `"multi": {"count", "price_jpy"}` で書く。`"count"` は 2〜11 の整数、`"price_jpy"` は多連の 1 回の購入の価格（`GRush.ShopApi.Price` のどれか）で、単発の価格 × `"count"` を超えない。合わない設定の抽選は警告を出して売らない。`products()` はその抽選を `"multi"` つきで返し、`purchase_multi` は `"count"` 回を確率どおりに引いて、1 回ごとに付与を pending に積み、`"draws"` を返す。1 回引くたびに付与するので、同じ多連の中で同じ買い切りが 2 度当たると、2 度目はかぶりの扱いになる。`GRushMockShop.lottery_draws`（sku の配列）を置くと、1 回目・2 回目…に当てるアイテムを順に決められる（単発の購入は先頭を使い、配列に無い回は `lottery_draw` に従う）。多連の無い抽選と抽選でない商品は `unavailable`。`GRushMockShop.purchase_status` の `"cancelled"` と `"pending"` は `purchase_multi` にも効く（`"redirecting"` は効かず、`"purchased"` を返す）。

```gdscript
GRushMockShop.products = [
    {"sku": "stage.extra", "name": "追加ステージ", "price_jpy": GRush.ShopApi.Price.YEN_300},
    {"sku": "potion.heal", "name": "回復薬", "price_jpy": GRush.ShopApi.Price.YEN_120, "type": GRush.ShopApi.ITEM_TYPE_CONSUMABLE},
    {
        "sku": "box", "name": "ふくびき", "price_jpy": GRush.ShopApi.Price.YEN_120,
        "type": GRush.ShopApi.ITEM_TYPE_LOTTERY,
        "odds": [{"sku": "stage.extra", "weight_bp": 1000}, {"sku": "potion.heal", "weight_bp": 9000}],
        "duplicate_policy": GRush.ShopApi.DUPLICATE_POLICY_FALLBACK,
        "fallback_sku": "potion.heal",
        "multi": {"count": 10, "price_jpy": GRush.ShopApi.Price.YEN_1000},  # 10 連を 1000 円で
    },
]
GRushMockShop.grant("potion.heal")  # 購入を通さずに付与を積む

GRushMockShop.purchase_status = GRush.ShopApi.PURCHASE_PURCHASED
GRushMockShop.lottery_draw = "stage.extra"
await GRush.shop.purchase_detail("box")  # value は {"status": "purchased", "sku": "stage.extra", "drawn_sku": "stage.extra", "fallback": false}
await GRush.shop.purchase_detail("box")  # 持っているので {"status": "purchased", "sku": "potion.heal", "drawn_sku": "stage.extra", "fallback": true}

GRushMockShop.lottery_draw = ""
GRushMockShop.lottery_draws = ["potion.heal", "stage.extra"]  # 1 回目と 2 回目。残りは確率どおり
var multi: Dictionary = await GRush.shop.purchase_multi("box")  # 10 回引いて、付与を 10 件 pending に積む
# multi["value"]["draws"][1] は {"sku": "potion.heal", "drawn_sku": "stage.extra", "fallback": true}
```

実績のモックは、`GRushMock.achievements`（既定は空）に置いた `Dictionary` を、Studio で定めた実績に見立てる。`key` のほかは省け、`title` は省くと `key`、`icon` は `trophy`、`hidden` は `false`。`key` の形が合わないものと、前のものと同じ `key` のものは外す。`list` は置いた順に返し、`unlock` は GameRush と同じ順で、形の合わない `key` を `invalidParams`、`GRushMock.signed_in = false` を `signInRequired`、置いていない `key` を `achievementNotFound` で断る。初めての解除だけ `newly_unlocked` が `true` で、解除した時刻は `GRushMock.achievement_unlocks`（`key` → UNIX 時刻のミリ秒）に持つ。`GRushMock.signed_in = false` の `list` は、どれも `unlocked` が `false`。解除していない隠し実績は `title` と `description` が `null`。トーストは出さず、呼び出しの間隔の上限と、プレイ中でない間の `unavailable` は再現しない。解除を消すときは `GRushMock.achievement_unlocks.clear()` を呼ぶ。

```gdscript
GRushMock.achievements = [
    {"key": "first_clear", "title": "はじめてのクリア", "description": "ステージ 1 をクリアする", "icon": "flag"},
    {"key": "secret_room", "title": "隠し部屋", "hidden": true},
]
await GRush.achievements.unlock("first_clear")  # value の newly_unlocked は true
await GRush.achievements.unlock("first_clear")  # 解除済みなので newly_unlocked は false
await GRush.achievements.list()  # secret_room は解除するまで title と description が null
```

**`unreliable_drop_rate` は既定 0 だが、出荷前に必ず 0 より大きくして試すこと。** WebSocket 中継では `unreliable` も落ちずに届くため、パケットが落ちる前提で書けているかを確認できる場所はエディタのモックだけになる。

### grush.json をモックで使う

ランキングの定義は、プロジェクトの直下の `res://grush.json` に書ける。書式は [SDK ガイドのランキング](https://gamerush.jp/sdk#leaderboards)。

- モックは、最初のランキングの呼び出しの前にこのファイルを読み、その枠を宣言する。ファイルが無ければ何もしない。書式の誤りはアップロードと同じ文言で警告し、その中身は使わない
- Web で書き出すと、このファイルが `index.html` の隣へ写る（アドオンの書き出しプラグインが写す。エクスポートダイアログ・`--export-release`・下の GameRush SDK Build のどれでも写る）。ファイルが無いのに書き出し先に `grush.json` が残っていれば、消さずに警告を出す（残ったままアップロードすると、その中身で定義を書き換える）。GameRush はアップロードされたビルドの最上位の `grush.json` だけを読む
- ファイルを自動で読むときは、`GRushMockLeaderboards.define` で同じ key を宣言してあればそちらを使う。`GRushMockLeaderboards.load_manifest(json_text)` に渡した定義は、`define` の宣言を置き換える。`load_manifest` を呼ぶと、ファイルは自動では読まない。`load_manifest` は誤りを `invalidParams` で返す
- `enabled: false` の枠は一覧に出ず、投稿と取得は宣言していない key と同じく `invalidParams` になる。grush.json で `minValue` / `maxValue` を書かなかった枠は、GameRush と同じく投稿を受けない
- `period` が `daily` / `weekly` / `monthly` の枠は、GameRush と同じ期間キー（UTC）を返し、期間が変わると空からやり直す
- `GRushMockLeaderboards.reset()` の後は、次のランキングの呼び出しでファイルを読み直す

## GameRush 向けの書き出し（任意）

`addons/grush_sdk_build/` は、GameRush 向けの推奨設定で Web 書き出しをするための別アドオン。使う場合は `addons/` へコピーし、`Project > Project Settings > Plugins` で **GameRush SDK Build** を **GameRush SDK とは別に**有効にする。Godot 4.3 以降と、Web 用の書き出しテンプレート（`Editor > Manage Export Templates`）が必要。

`export_presets.cfg` に **「GameRush Web」** という名前のプリセットを作り、既にあれば推奨値へ書き戻す（ほかのプリセットには触れない）。スレッドは無効（GameRush の配信は COOP/COEP ヘッダを送らない）、スマホ向けテクスチャ圧縮（ETC2/ASTC）は既定で有効、`addons/grush_sdk_build/*` は書き出しから除外される。書き出し先がプロジェクト内なら、その親フォルダ（既定では `build/`）に `.gdignore` を置いて取り込み対象から外す（親フォルダにほかのファイルがあるときは置かずに警告する）。プロジェクト直下のフォルダには書き出せない。

エディタでは `Project > Tools` の2項目から使う。

| メニュー | 内容 |
|---|---|
| `GameRush: 書き出し設定を確認` | 「GameRush Web」の現在値と推奨値を並べて表示し、「推奨を適用」でプリセットだけを書き換える |
| `GameRush: 推奨設定で書き出す` | 書き出し先を選び、プリセットを推奨値にしてから書き出し、サイズと警告を表示する |

エクスポートダイアログを開いたまま使った場合は、閉じて開き直すと新しいプリセットが見える（エディタはプリセットをメモリに持っている）。書き出し中はエディタが固まったように見える。

コマンドラインからも同じことができる（CI 向け）。

```sh
godot --headless --path . --script res://addons/grush_sdk_build/grush_build_cli.gd -- --output build/gamerush
```

`--no-mobile-textures` でスマホ向けテクスチャ圧縮を外し、`--preset-only` でプリセットだけ書いて書き出しを省く。出力は `[grush-build] ` で始まる行で、変更した設定は `set <key>: <旧> -> <新>` と出る。

| 終了コード | 意味 |
|---|---|
| 0 | 成功（目安の 15MB を超えたときは警告だけ出る。30MB 以上は危険） |
| 1 | 書き出し失敗（多くは書き出しテンプレートの未インストール） |
| 2 | 引数・Godot のバージョン・書き出し先（プロジェクト直下、`addons/`、`.godot/`）が不正 |
| 4 | GameRush のアップロード上限（2000 ファイル / 100MB）を超えた |

## AI エージェント向けの文書

`addons/grush_sdk/agents/` に、AI エージェント（Claude Code・Codex など）が読むための GameRush の文書を同梱している。中身は [開発者向けページ](https://gamerush.jp/developers) と同じで、守ることと文書の地図を `AGENTS.md` にまとめてある。フォルダに `.gdignore` を置いてあるので、エディタは取り込まず、書き出しにも入らない。

**GameRush SDK** を有効にして、メニューの `Project > Tools > GameRush: AI エージェント向けの文書を入れる` を実行すると、プロジェクトの根（`res://`）に入れる。

- `.gamerush/` へ文書を写す。`.gamerush/AGENTS.md` には SDK の版が入る。前の版の `.gamerush/docs/` は消して入れ直す
- プロジェクトの `AGENTS.md`（無ければ作る）と、あれば `CLAUDE.md` に、`.gamerush/AGENTS.md` を指す段を `<!-- gamerush-agents:begin -->` と `<!-- gamerush-agents:end -->` で囲んで足す。もう一度実行すると、その段だけを書き換える
- SDK を上げたら、もう一度実行する

## サンプル

`samples/` の `.gd` を、空のシーンのルート `Control` ノードへ付けるだけで動く（シーンファイルは持たない）。

| サンプル | 内容 |
|---|---|
| `samples/score_attack/score_attack.gd` | 疑似IDの取得と表示名の同意要求 |
| `samples/duel/duel.gd` | 2人対戦。エディタではモックの対戦相手が動く |
