# AdSpeedHack 引き継ぎメモ

最終更新: 2026-11-30（v1.11.0）

表記ルール:
- **[事実]** … コードを読んで確認できたこと
- **[仮説]** … まだログや実機で確認していないこと
- 「ビルド成功」と「実機で動作確認済み」は分けて書く

---

## 1. 開発の進め方（決定事項）

- GitHub リポジトリを唯一の置き場にする（Drive は使わない）
- 修正は main に直接 push → GitHub Actions（macos-15 + Theos）が自動ビルド
  - ビルド対象のパス: `Runtime.m` / `Makefile` / `VERSION` / `.github/workflows/build.yml`（この NOTES.md の変更ではビルドは走らない）
  - 成果物: `AdSpeedHack_ver.<VERSION>.dylib`
- 実機テストはユーザーが行う（Actions の成果物の dylib をサイドロードアプリに入れる）
- ログ（アプリの Documents/AdSpeedHackLogs/ver.x.y.z/*.jsonl）はチャットに直接添付してもらう
- 手元は Windows のみ。ローカルではビルドしない
- **ログなしで値をいじって当てずっぽうに試さない**。原因が分かってから修正する
- 既存の仕様を変えたり削除したりする前に相談する

## 2. 決定済みの仕様

- 報酬コールバック、SDK のイベント、ネットワーク応答、報酬状態は**偽装しない**
- 報酬の成功／失敗はログ上で推定しない（`wk_coverage_summary` の note にも明記）
- 通常の広告は全速で早送りする
- 問題ファミリー（下記）は早送りはするが、実時間 25 秒たつまで動画を最後まで再生させない
  - 25 秒は仮の値。下限は未確認

## 3. コード構成（Runtime.m 1 ファイル、約 1600 行）

| 行（目安） | 内容 |
|---|---|
| 1–420 | ログ基盤（番号付き JSONL、99 本で Archive にまとめる、Archive は 10 本まで）、広告の指紋（fingerprint）生成 |
| 420–432 | 速度などの定数 |
| 434–671 | `AdSpeedHTML5Script` … WKWebView に注入する JS（加速本体） |
| 673–794 | `AdSpeedDiagnosticScript` … 状態を取るだけの診断 JS |
| 796–1138 | 広告セッション管理（1 広告 = 1 ログファイル、再接続ロジック） |
| 1160–1348 | `AddSpeedHackProbeWKWebView` … 診断 JS を実行してログに書く |
| 1361–1403 | 注入スケジュール（ナビゲーションごとに 0〜25 秒の 10 回） |
| 1430–1465 | AVPlayer フック |
| 1467–1561 | WKWebView フック |
| 1563– | constructor でメソッド差し替え |

### 定数（[事実]）
- AVPlayer 倍率 `kAVPlayerMultiplier = 600`
- HTML5 動画の playbackRate `16`
- シーク: 100ms ごとに +0.75 秒
- JS タイマー（setTimeout / setInterval）: 20ms 超の遅延を 1/8 に
- プレイアブル広告: 1.8 秒後に最大の canvas の中央を 1 回クリック（top document と同一オリジン iframe）
- 注入／プローブのタイミング: ナビゲーション後 0, 0.5, 1, 2, 3, 5, 8, 12, 18, 25 秒

### フック（[事実]）
- AVPlayer: `setRate:` を 600 倍にして渡す。`rate` の getter は実際の値の 0.5 倍を返す
- WKWebView: `loadRequest:` / `loadHTMLString:baseURL:` / `loadData:...` / `loadFileURL:...` / `reload` / `reloadFromOrigin` の後に注入をスケジュール。`removeFromSuperview` / `didMoveToWindow` はセッション終了の判定とログ用

### 広告セッション（[事実]）
- 開始条件は「強い証拠」だけ: top document に video か canvas がある、または同一オリジン iframe の中に video/canvas がある、または AVPlayer が rate≠0 で動いた
- iframe しかない場合は「弱い候補」として記録するだけでセッションは作らない
- 最後に参加していた WebView が外れてから 6 秒でセッション終了
- 証拠が 40 秒途切れたら stale 扱い
- 直前のセッションと、6 秒以内・同じ指紋・creative ID が矛盾しない、なら同じログに再接続

## 4. 広告ファミリーごとの状況

判定は動画ファイル名の先頭（`file://` の後）で行う。

| ファミリー | マーカー | 状況 |
|---|---|---|
| Gossip Harbor | `oe8f937c_` | 実時間 25 秒保持の対象。実機での成否はまだ記録なし |
| VoidPet | `o9147b6a_` | 同上 |
| Meje Kyodan | `o6b5ee74_` | 同上 |
| それ以外 | — | 全速で早送り |

> 各ファミリーで「何秒なら通るか」「何で失敗と判定されているか」はまだ分かっていない。
> 2026-11-30 時点でユーザーの環境では上の 3 ファミリーの広告は出てこなくなっている。

### Unity Ads の Luna プレイアブル（2026-11-30 のログ 3 本から）

対象アプリ: `com.frogmindgames.rumblestars`。3 本とも Unity Ads の `ad-viewer.v1.78.1-ad-viewer.html` の中で表示されていた。

| ログ | ユーザーの症状 | ログで見えたこと [事実] |
|---|---|---|
| 成功 | 成功 | 60 秒の mp4 が 16 倍速で約 2 秒で `ended`。その後のプレイアブルはログに出ていない |
| ねこ | 動画はスキップされるが、その後のプレイ時間が長い | `ad_flow_type: video+playable`。60 秒の動画は数秒で `ended`。その後 `about:srcdoc` の同一オリジン iframe（canvas 1 枚）で Luna プレイアブル（`lunaPlayableAnalytic` の initialized → started → displayed）が始まる |
| toby | 早送りが効かない | 動画なし。最初から `about:srcdoc` の同一オリジン iframe（canvas 2→5 枚）のプレイアブル |

- [事実] プレイアブルの iframe には加速処理が入っている（`iframe_acceleration_installed_count: 1`）。それでも体感では速くなっていない
- [事実] top document の canvas は 0 枚なので、top 側の canvas タップ（poke）は動いていない。iframe 側の poke が動いたかはログに出ない
- [事実] 3 本とも `ad_session_ended` がない。広告を閉じた時刻がログに残っていない（WebView が `removeFromSuperview` で外されていない可能性）
- [仮説] Luna のゲームループが `requestAnimationFrame` と `performance.now()` で時間を測っていて、`setTimeout` / `setInterval` の加速では速くならない
- [仮説] 閉じるボタンが出るまでの時間を、プレイアブルではなく ad-viewer（top document）か SDK 本体が管理している
- [仮説] プレイアブルが加速処理より先に `setTimeout` を自分の変数に取っておいていて、差し替えが効いていない
- この 3 つを見分けるには追加の診断が必要 → v1.11.0 で診断を追加（下記 6 を参照）
- ユーザーの観察: プレイアブル中にカウントダウン表示はない。最後まで遊ばないと終わらない可能性がある（はっきりしない）

### 2026-11-30 v1.11.0 のログ 9 本（`com.runawayplay.dragons`）

| ログ | ネットワーク | 種類 | 結果 | ログで見えたこと [事実] |
|---|---|---|---|---|
| 成功 タイミー / 成功 モンスターサバイバル | 不明（AVPlayer） | 動画 | 成功 | AVPlayer 600 倍のみ |
| 成功 チート勇者 | Moloco | 動画 180 秒 | 成功 | 180.1/180.5 秒で `paused`・`ended:false` のまま止まっていたが成功 |
| 成功 まものダンジョン | Moloco → Unity | 動画 30 秒 | 成功 | 約 1 秒で `ended` |
| 失敗 IQ（加速あり・報酬なし） | AppLovin | 動画 60 秒（ネット配信の mp4） | 報酬なし | 約 4.6 秒で 59.65 秒までシーク → そこで約 10 秒止まる（timeupdate なし。バッファ待ちとみられる）→ 15.4 秒で `ended` → 22 秒で閉じる |
| 失敗 carevolve の続き | AppLovin | プレイアブル | 失敗 | `about:srcdoc` iframe。iframe 内 rAF 約 50〜60 回/秒、setTimeout は計 72 回（最初に 20000ms が 1 回）。約 98 秒で閉じる |
| 失敗 モンスターサバイバル（加速しない） | AppLovin | プレイアブル | 加速しない | 同じく srcdoc iframe。約 69 秒で rAF 4050 回、`Date.now` 77049 回、setTimeout 16 回（最大 5000ms） |
| 失敗 carevolve / 成功.jsonl | — | — | — | 別セッションの終わりの 1〜4 行だけ。ファイル名の変更でログが分かれた可能性 [仮説] |

プレイアブルの仮説の判定:
- 仮説 1（ゲームループが rAF / 時計ベース）→ **ほぼ確定 [事実]**。iframe 内は rAF と `Date.now` が大量で、setTimeout はほとんど使われていない。今の setTimeout 加速ではゲームの進みは変わらない
- 仮説 3（加速より先に setTimeout を取られている）→ **否定 [事実]**。加速が入ったのは iframe の perf 210〜347ms で、ゲームの rAF が始まる前。差し替えも最後まで残っている（`*_wrapped` はすべて true）
- 仮説 2（閉じるまでの時間を外側が数えている）→ **未確定**。top の setTimeout は最大 2000〜4000ms で、長いカウントダウンの痕跡はない。SDK のネイティブ側で数えている可能性は残る

AppLovin 動画（IQ）:
- [仮説] AppLovin は実際に再生された時間（実時間）を見ていて、シークで飛ばした分は数えていない。v1.10.0 の問題ファミリー（実時間 25 秒保持で通るようになった）と同じ種類の判定かもしれない
- [事実] シーク先が未読み込みで、59.65 秒の位置で約 10 秒止まっていた

ログの取り方の問題 [事実]:
- 1 回のナビゲーションで注入の予約が 3 回入っていて、初期プローブが 3 重になっている（session_id が 3 つ）。v1.10.0 から（延長プローブは 1 回だけ）
- 「ログに残らない広告」が 2 本あった。WKWebView / AVPlayer 以外で再生しているのか、直前のセッションのファイルに混ざったのかは未確認


### 25 秒保持の実際の動き（[事実]）
- JS 側 `refreshMinimumRealTime()` が、ページ内か同一オリジン iframe 内にマーカー付きの要素を**最初に見つけた時刻**から 25 秒を数える（広告開始時刻からではない）
- 保持中もタイマー加速・動画の倍速は続く（`accelerationEnabled()` は常に true を返す）
- 保持中は top document の video を「長さ − 2 秒」で止める（`v.pause()`）
- 25 秒たつと `minimum_real_time_released` を記録

## 5. コードを読んで見つけた点（未解決）

### 5-1. 保持で止めた動画が、解除後に再生し直されない可能性 — **[事実] + [仮説]**
- [事実] シークのループ（`installVideoSeekBoost`）は最初に `if(v.paused||v.ended)continue;` で一時停止中の動画を飛ばす
- [事実] そのため、同じループ内の `if(v.paused)v.play();` には到達しない（実質的に死んでいるコード）
- [事実] 保持中に `v.pause()` した動画を、25 秒後に再開する処理は他にもない
- [仮説] 広告側が自分で再開しない限り、問題ファミリーの動画は「終了 2 秒前で止まったまま」になり、`ended` が来ないことで失敗している可能性がある
- 確認方法: ログの `wk_probe` で `paused:true`、`currentTime ≈ duration − 2`、`ended:false`、`minimum_real_time_safe_to_close:true` が並んでいるか

### 5-2. 解除後の様子がログに残らない — **[事実]**
- プローブはナビゲーション後 25 秒が最後。保持は「マーカー検出」から 25 秒なので、解除は必ず最後のプローブより後になる
- つまり今のログでは、解除後に動画が終わったか・止まったままかが見えない
- 非同期イベント（`async_diag_events`）もプローブのときにしか回収されないので、解除後のものは取れていない
- → 5-1 を確かめるには、プローブを解除後まで延ばす必要があるかもしれない（相談事項）

### 5-3. 同一オリジン iframe の中の動画は保持されない — **[事実]**
- `installSameOriginFrameAcceleration` 内のシークは常に「長さ − 0.35 秒」まで進め、25 秒保持を見ていない
- マーカーの検出自体は iframe 内も見ているので、iframe 内に問題ファミリーの動画があると「検出はされるが保持されない」
- [仮説] 問題ファミリーが iframe 内で動画を出しているかは未確認。ログの `iframes[].child_video_count` で分かる

### 5-4. 使われていない仕組み — **[事実]**
- `gAddSpeedHackAdSessionNeedsProblemTail` は YES になる場所がない
- JS の `window.__ash_problem_tail_seconds` と `window.__adspeed_endcard_mode` は代入される場所がない
- → 「末尾 20 秒を等速再生する」仕組み（problem tail）と endcard モードは今は動いていない。ログの `problem_tail_*` は常に 0 / false
- 消すか残すかは相談してから決める

### 5-5. 25 秒が複数か所に直書き — **[事実]**
- JS 本体 `MINIMUM_REAL_MS=25000`、診断 JS に 3 か所、ObjC 側 `@25.0` に 1 か所
- 値を変えるときは全部そろえる必要がある（変えるなら定数 1 つにまとめたい）

### 5-6. AVPlayer の扱い — **[事実]**
- AVPlayer 経由の動画には問題ファミリーの判定も保持もない
- `rate` getter が 0.5 倍を返す理由はコードからは分からない（600 倍を隠す意図なら 1/600 のはず）。経緯を知っていたら教えてほしい

## 6. 次にやること

v1.11.0（診断だけ追加。加速の動きは v1.10.0 と同じ）でログを取ってもらう。ログの場所は `ver.1.11.0/`。

見るところ:
- `iframes[].timing` の `raf` / `perf_now` / `set_timeout` の回数 → 多いのが rAF と perf_now なら仮説 1（ゲームループが rAF ベース）
- `long_delays` に数十秒の遅延があるか、それが top か iframe か → 閉じるまでの時間を誰が数えているか（仮説 2）
- `iframe_accel_installed` の `installed_perf_ms` と Luna の `initialized` の時刻 → 加速が後から入っていないか（仮説 3）
- `*_wrapped` が false になっていないか（ゲーム側に上書きされていないか）
- 延長プローブで、プレイアブルの終わりの時刻と `lunaPlayableAnalytic` の後半のイベント（終了・CTA など）が取れるか

原因が分かってから修正方針を決める。25 秒の下限探しは後回し。

## 7. 変更履歴

- v1.10.0（引き継ぎ時点）: 問題ファミリーの 25 秒保持、指紋による短時間のログ再接続
- 2026-11-30: NOTES.md 作成（コードの変更なし）
- 2026-11-30: ログ 3 本（成功 / ねこ / toby）を見て、Luna プレイアブルの状況を追記（コードの変更なし）
- 2026-11-30: v1.11.0 のログ 9 本を見て、AppLovin のプレイアブル / 動画の状況を追記
- v1.11.0（2026-11-30）: 診断だけ追加。延長プローブ（30〜180 秒、5 秒ごと、診断スクリプトだけ実行）、タイミング系 API の呼び出し回数（そのまま通すだけ）、iframe に加速が入った時刻、WebView の表示状態。JS は node で構文チェックと簡易な動作テスト済み。ObjC は手元でビルドできないので Actions で確認する
