# Salad AMD (RX 9060 XT) tela-rocm 検証イメージ

SaladCloud の RX 9060 XT クラスで tela-rocm が WSL2 経由で回るか、
実 16GB での常駐予算・速度・LoRA fold・Spectral 画質を確かめるための
検証用イメージ定義一式。ビルドは GitHub Actions（採用済み）。
リポジトリ作成・push・ワークフロー実行・Salad 入金はまだしていない。

**状態: 未ビルド。** 作成した VM には docker/podman が無く（RAM 約 7.8GB）、
実イメージビルドは実施していない。Dockerfile / スクリプトは公式手順を
読んで書いたが、ビルドが通ること・イメージサイズ・実機動作は未確認。

## 中身

| ファイル | 役割 |
|---|---|
| `Dockerfile` | multi-stage。builder で tela-rocm を 3arch fatbin ビルド、runtime は ROCm 7.2.4-complete + ffmpeg + スクリプト |
| `scripts/entrypoint.sh` | ゲート実行後 sleep（再起動ループ課金防止）。`EXIT_AFTER_GATE=1` で終了 |
| `scripts/verify.sh` | ゲート 1〜5。`GATE` 環境変数で選択 |
| `scripts/download-models.sh` | モデル約 39GB を起動時 DL（再開可） |
| `scripts/common.sh` | ログ・結果アップロード・共通レンダー引数 |
| `prompts/smoke.txt` | 無害なテストプロンプト（紙飛行機） |
| `.github/workflows/build.yml` | 手動実行でビルド→GHCR push、圧縮サイズ報告 |

私的素材（参照画像等）と実プロンプト本文は含めていない。
実行時に `FIRST_FRAME_URL` / `PROMPT_TEXT` / `PROMPT_FILE` で渡す。
未指定なら text-to-video のスモークとして回る。

## 根拠にした公式情報（2026-12-25 確認）

- Salad: 全コンテナ WSL2 内、GPU は `/dev/dxg` 経由（`/dev/kfd` 無し）、
  イメージに ROCm 7.1 以上必須（7.0 以下は列挙失敗）、`rocminfo` 同梱、
  `LD_LIBRARY_PATH`/`PYTHONPATH` 上書き禁止（ホスト注入パスを消すため）、
  イメージ圧縮 35GB 以内、永続ボリューム無し、running 秒課金。
  https://docs.salad.com/container-engine/reference/amd-gpus
- tela-rocm: v0.5.23-rocm.1、9060 XT Community Verified
  （Windows 11 / HIP SDK 7.2）、デフォルト arch `gfx1201;gfx1200;gfx1100`、
  ROCm 7.2.4 / CMake ≥3.24 / Ninja / rocBLAS・hipCUB / ffmpeg。
  https://github.com/jaseyou/tela-rocm （pin: `41711ed1c656838ce8d0a841108db2fdf9e99c75`）
- モデル: `docs/cli.md` の手順どおり
  - `Comfy-Org/MiniMax-H3`: FL2VA INT8 DiT 21GB、video VAE、audio VAE
  - `sfumato-ai/MiniMax-H3-INT4`: Qwen3-VL 32B INT4 14.73GB
    （`--quant text=w4a8` はこのファイル必須。無ければ即エラー）
  - LoRA V4 は LoRA URL 直渡し（tela が DL・キャッシュする）
- ベースイメージ実在確認（Docker Hub、2026-12-25）:
  `rocm/dev-ubuntu-24.04:7.2.4-complete` 圧縮 6.89GB、
  `:7.2.4`（slim）圧縮 1.13GB。slim に rocBLAS/hipCUB/rocminfo が
  揃うか未確認のため -complete を採用。最終イメージ圧縮サイズは
  未ビルドのため未確認（ベース 6.89GB + tela バイナリ/assets 程度で
  35GB 制限には十分収まる見込み）。

注意点:

- **LiteCa は tela-rocm 未取り込み**（`--step-cache` は off/reuse/tea/taylor のみ）。
  ローカル 2080S 条件（spark+liteca）と完全一致にはならない。
- **`--vram-budget` は DiT 常駐予算で総量キャップではない**
  （7900 XTX で 16gb 指定時ピーク 22.53 GiB）。16GB カードに 16gb 指定は不適切。
  ゲート 4 は 6/8/10gb を振る。
- Salad の AMD クラス一覧・9060 XT 単価は公式料金表に無く未確認
  （Portal/API 確認が正）。第三者集計では 7900 XTX $0.066〜0.168/hr 程度。

## ビルド場所の選択肢

### A. 子機（X395 系）でビルド

2026-12-25 SSH 確認済みの状態: AMD Family 23・8 スレッド、
C: 465GB 中空き 240GB、git/winget あり、**WSL 未インストール（ディストロなし）、
Docker なし**、RAM 総量は標準ユーザー権限で CIM 拒否のため未確認
（プロセス合計 9.2GB）。

前提と負荷:

- WSL2 + Ubuntu + Docker（Docker Desktop か WSL 内 docker-ce）の導入が
  管理者作業で、再起動の可能性がある。**この作業ではインストールしていない。**
- HIP 3arch（gfx1201/gfx1200/gfx1100）コンパイルは重い。8 スレッド機で
  数十分〜数時間級の可能性があり、RAM 未確認のため `BUILD_JOBS` を
  下げる（例: `--build-arg BUILD_JOBS=2`）調整が要るかもしれない。
  ベースイメージ pull だけで圧縮 6.89GB、展開後は数十 GB 級のディスクを使う
  （空き 240GB なら容量自体は足りる見込み）。
- レジストリ push のアップロード量は最終イメージ圧縮サイズ分
  （ベース 6.89GB + 追加分）。自宅回線の上り速度次第で数十分級があり得る。
  Salad 側は pull 時に無課金（割当・イメージ DL・cold start は無課金）なので、
  課金面の損は無いが、検証のたびにイメージを直すと毎回この転送がかかる。

### B. GitHub Actions でビルド（採用、2026-12-25 ユーザー選択）

`.github/workflows/build.yml` を用意済み。`workflow_dispatch` 手動実行のみで、
push では何も動かない。ubuntu-latest でディスク空き確保（プリインストール
ツールチェーン削除）→ buildx ビルド → GHCR へ
`ghcr.io/<owner>/salad-tela-rocm-verify:{latest,sha-<commit>}` を push し、
最後にマニフェストのレイヤ合計（圧縮サイズ）をログと Step Summary に出す。
timeout は 350 分（GitHub-hosted ジョブ上限 360 分の手前）。
provenance/SBOM 証明マニフェストは無効化してある（Salad の pull が
unknown/unknown エントリで混乱するのを避けるため）。

ビルドキャッシュは **registry cache**（`:buildcache` タグ、`mode=max` で
builder ステージ込み）を採用。Actions cache はリポジトリあたり 10GB 上限で、
ROCm ベース圧縮 6.89GB だけでもほぼ埋まり、HIP コンパイル結果まで
入らないため。GHCR のコンテナイメージ保存・転送は現行 docs では無料
（"currently free"、将来変わり得る）。

#### Salad は private GHCR イメージを pull できる（公式 docs 確認済み）

- Salad は Public/Private 両レジストリ対応で、GHCR 専用ガイドがある。
  Portal で Private Registry → GitHub Container Registry を選び、
  ユーザー名 + PAT + イメージ名を入れる。認証情報は pull して Salad の
  暗号化ストレージに入れる間だけ保持され、ノードへは 1 回限りの
  アクセストークンで配る、と docs に明記。
  https://docs.salad.com/container-engine/explanation/infrastructure-platform/container-registries
  https://docs.salad.com/container-engine/how-to-guides/registries/github-ghcr
- GHCR パッケージは初回 publish 時デフォルト private（public リポジトリから
  でも自動では public にならない）。つまり**イメージは private のまま**で
  Salad に渡せる。public 化は不要で、public 化すると private に戻せない。
- PAT は Salad ガイドが `packages:write` と書いているが、pull だけなら
  classic PAT の `read:packages` で足りるはず（未実測）。まず read-only で
  試し、認証失敗したらガイドどおりにする。PAT はユーザーが GitHub で発行し
  Salad Portal に直接入れること。リポジトリ・チャット・イメージには入れない。
- 仮に public イメージにしても中身は ROCm + tela-rocm バイナリ +
  検証スクリプトのみで、モデル・私的素材・実プロンプトは含まない。
  ただしスクリプトには LoRA の LoRA URL が書いてあるので、
  public リポジトリ/イメージは「NSFW LoRA 検証をしている」こと自体が
  アカウント名と紐づいて見える点だけ注意。

#### private / public リポジトリのトレードオフ（公式 docs、2026-12-25 確認）

| | public リポジトリ | private リポジトリ |
|---|---|---|
| 標準ランナー | 4 CPU / 16GB RAM | 2 CPU / 8GB RAM |
| 分数 | 標準ランナーは無料・無制限 | Free プランは月 $12 分の compute（標準 Linux $0.006/分換算で 2,000 分相当）。超過は課金 |
| ディスク | 公称 14GB（空き確保ステップで実質は増える） | 同左 |
| ジョブ上限 | 6 時間 | 6 時間 |
| コードの見え方 | 誰でも見える（LoRA URL 含む） | 自分だけ |

- https://docs.github.com/en/actions/how-tos/write-workflows/choose-where-workflows-run/choose-the-runner-for-a-job
- https://docs.github.com/en/billing/concepts/product-billing/github-actions
- https://docs.github.com/en/actions/reference/limits

収まる見込み: ディスクは公称 14GB でも、プリインストール削除で数十 GB 級の
空きを作るのが定石で、ベース展開＋builder＋runtime＋キャッシュでも
足りる見込み（未実測）。時間は HIP 3arch コンパイル次第で未実測だが、
public の 4 コアなら 6 時間上限に当たる可能性は低いと見る。private の
2 コア/8GB は倍遅く、並列度を落とさないとメモリ不足の恐れがあるため、
ワークフローは private なら `BUILD_JOBS=2`、public なら 4 を自動選択する。
private でも 1 回のビルドが数十分〜2 時間級なら月 2,000 分枠に収まる。

**推奨: public リポジトリ + private GHCR パッケージ（Salad へは PAT）**。
4 コア/16GB・分数無制限でビルドが速く確実で、イメージ自体は非公開のまま。
唯一の代償は検証スクリプト（LoRA URL 含む）が公開されること。
それが嫌なら private リポジトリでも成立する（遅いだけ）。

#### 手順（承認後）

1. GitHub にリポジトリ `salad-tela-rocm-verify` を作る（public/private は上記で決定）
2. このディレクトリの中身を push する（`Dockerfile` / `scripts/` /
   `prompts/` / `.github/workflows/build.yml` / `README.md` / `.dockerignore`）
3. Actions タブ → build → Run workflow（手動実行）
4. ログの Step Summary で圧縮サイズが 35GB 以内か確認。
   GHCR パッケージが private になっていることも確認
5. classic PAT（`read:packages`）を発行し、Salad Portal の
   Private Registry 設定にユーザー名 + PAT + イメージ名を入れる
6. Salad デプロイ設定値（下記）でゲート 1 から実行

必要な承認事項: リポジトリ作成（名前・公開範囲）、push、Actions 手動実行、
PAT 発行、Salad 入金 $5。いずれも未承認・未実施（2026-12-25 時点）。

## Salad デプロイ設定値（案）

| 項目 | 値 |
|---|---|
| GPU クラス | RX 9060 XT 16GB 単独（他クラスと混ぜない。混ぜると arch 判定が曖昧になる） |
| レプリカ | 1 |
| RAM | 60GB（最大。モデル常駐＋オフロード用。最低でも 32GB） |
| ディスク | 100GB 以上（モデル約 39GB + 結果 + 一時ファイル。最大 250GB） |
| 優先度 | ゲート 1〜3 は Low、ゲート 4 は中断回避に High/Medium |
| 環境変数 | `GATE=1` から段階的に。`UPLOAD_URL`（presigned PUT URL 推奨）、必要なら `HF_TOKEN` / `LORA_URL` / `FIRST_FRAME_URL` / `PROMPT_TEXT` |

ゲートごとにコンテナグループを作り直すか、`GATE` を変えて再デプロイする。
モデル DL は毎回発生する（永続ボリューム無し）ので、ゲート 3〜5 は
`GATE=all` で 1 回の割当にまとめる方が DL 1 回で済む。ただし失敗時の
切り分けは段階実行の方が楽。コスト上限の目安は DL 込み総 running
2 時間でも $0.2〜0.4 程度（単価未確認のため幅あり）、最低入金 $5 の範囲内。

終わったら Portal でコンテナグループを停止/削除すること
（entrypoint は sleep し続けるので、放置すると課金が続く）。

## ゲートと成功判定

| ゲート | 内容 | 成功判定 | 失敗時の切り分け |
|---|---|---|---|
| 1 | `rocminfo` + `amd-smi` 列挙 | gfx1200 と VRAM 約 16GB 弱が見える | WSL2/ROCm 版/`LD_LIBRARY_PATH` 要因。tela 無関係 |
| 2 | `tela --version` + `tela doctor` | 起動し doctor が通る | ビルド/arch 要因 |
| 3 | モデル DL + 864x480・124f・4 steps + LoRA fold | 完走し mp4 が出る | fold 失敗時は LoRA 無しで自動再試行し、エンジン可否と分離 |
| 4 | 544x960・243f・20 steps、`--vram-budget` 6/8/10gb | OOM なし完走、ピーク VRAM と所要時間取得 | OOM は常駐予算要因。予算を下げて再試行 |
| 5 | 短尺で Spectral ON/OFF 同 seed | 両方完走しフレーム比較できる | ON のみ崩れ=Spectral 要因、両方=カーネル/量子化要因 |

結果は `$RESULT_DIR`（既定 `/work/results`）にログ・mp4・`summary.txt`。
`UPLOAD_URL` があればゲートごとに tar.gz を PUT する（中断対策）。

## 未確認点まとめ

- イメージビルド成否・最終圧縮サイズ（未ビルド）
- Salad に 9060 XT クラスが実際に選べるか・単価（Portal 確認が正）
- WSL2 経由（/dev/dxg + librocdxg）で tela-rocm が動くか（本検証の目的）
- 実 16GB での推奨 `--vram-budget`・ピーク VRAM・実速度
- LoRA fold の tela-rocm 実績、Spectral の画質影響
- Salad 規約上の NSFW 生成可否（明示禁止も許可も未確認。スモークは無害プロンプト）
- GitHub Actions ランナーで実際にビルドが収まるか（ディスク・時間・メモリ、未実測）
- Salad へ渡す PAT が `read:packages` だけで足りるか（ガイドは `packages:write` と記載）

## 次に決めること

1. リポジトリ名と公開範囲（推奨: `salad-tela-rocm-verify`、public リポジトリ +
   private GHCR パッケージ。スクリプト公開が嫌なら private）
2. push と Actions 手動実行の承認
3. ビルド確認後に PAT 発行、Salad 入金 $5、ゲート 1 から実行するか
