# CirrusEngine

C++20 / Direct3D 11で動く描画エンジンです。風で波打つ草原と川沿いを歩きながら、RDR2の公開技術資料を参考に実装した雲・雲影・光散乱・天候を確認できます。静的glTFのPBR描画にも対応します。

![草原、川、実標高データから作った稜線。1080pの実機描画](docs/landscape-study/figures/valley-after.jpg)

[川岸から見た草と水面の近景](docs/landscape-study/figures/river-after.jpg)

[草・水・山の変更前後を比較](docs/landscape-study/index.html) · [C++からHLSLまでのプログラム解説](docs/landscape-study/README.md) · [実写と4Kの雲の比較](docs/sky-study/README.md) · [雲と雲影の速度・画質比較と4K画像](docs/cloud-transport/README.md)

画像比較の `index.html` は、クローンしたフォルダからブラウザーで開くとスライダーを操作できます。

## 雲海の上を飛ぶ

[cloud-sea.cmd](cloud-sea.cmd) を開くと、高度3,900 mから、山の稜線へ向かって低い層積雲を見渡せます。右ドラッグで視線を変え、WASD で水平移動、E / Q で上昇・下降、Shift で加速、R で初期位置へ戻ります。F1 で操作パネルを隠せます。

```powershell
# 日の出直後。低い光が横から差し、房の間に青い影が残る
.\cloud-sea-dawn.cmd

# 同じ視点から毎秒400 mで自動飛行。P で一時停止
.\cloud-sea.cmd --camera-path cruise

# 既存の俯瞰カメラと高層の薄雲を使い、天候だけを雲海に変更
.\start.cmd --camera overview --weather sea
```

**6 キー / SEA** で他の視点からも雲海に切り替えられます。天候の切り替えではカメラの位置は変わりません。F10 の上書き値が残っている場合はパネルでリセットしてください。雲海用のランチャーは高層の2D雲を隠します。通常版は太陽高度17度、[朝焼け版](cloud-sea-dawn.cmd) は2.8度です。どちらにも引数を追加できます。

雲底は1,000 m、厚みの上限は1,250 mです。F10 の被覆率は密度の閾値を変えます。値を下げると雲海に切れ目ができます。

日中の Classic 雲海は **F10 → BASE → SEA BLEND** で、雲塊の大きさと細かな房の出方を1%刻みで調整できます。最初から基本パネルが表示されている場合は、一番下のスライダーを動かします。

| SEA BLEND | 日中の自動横幅 | 見た目 |
| --- | --- | --- |
| 0% | 1.0倍 | 従来の細かな起伏が広い面にも出ます。 |
| 50% | 1.5倍 | 広い面の細かな房を減らし、雲頂や斜面に残します。 |
| 100%（標準） | 2.0倍 | 大きな雲塊がつながり、発達した頂と輪郭に細部が集中します。 |

画像を2回描いて混ぜる処理はありません。3Dノイズの横幅、雲頂の起伏、侵食と陰影の強さを一緒に変えます。先に `HORIZONTAL SIZE` を手動で指定すると、その横幅を保って房と陰影だけを調整できます。`EDGE DETAIL` は別の調整で、標準値は1倍です。`RESET TO WEATHER` で手動値を解除し、100%の自動設定に戻ります。朝焼け、他の天候、Cumulus の雲形はこのスライダーの影響を受けません。

起動時に割合を指定する場合は `cloud-sea.cmd --cloud-sea-blend 50` のように0～100の整数を渡します。F12の診断JSONには `cloud_settings.sea_blend_percent` と実際の `horizontal_size` が記録されます。

* [配置マップ](shaders/noise.hlsl) では、長い波の上に大きな雲の塊を置き、上昇域だけに小さな房を足します。雲頂の上限に近づくと伸びを緩めます。この分布は天候が変わったときに再計算し、飛行中は風で流します。F3 の `CLOUD PLACEMENT` では R が被覆率です。Classic 雲海では G に雲頂の高さと周囲の傾きから求めた房の強さを記録します。Cumulus の G は上層の被覆率です。
* [密度と風](shaders/common.hlsli) では、雲底をつないだまま上部を風下へ曲げます。日中の Classic は隣り合う房で3Dノイズの縦方向の縮尺を揃えます。雲頂の高低差で模様が筋状に伸びるのを防ぎます。低く緩やかな面は細かな侵食を平均値で近似し、発達した雲頂や輪郭の急斜面には小さな房と陰影を残します。近景のボクセル、遠景のレイマーチ、雲影は同じ変形を使います。
* [雲の照明](shaders/clouds.hlsl) では、太陽が低いときに影へ回り込む青い天空光を補います。日中は太陽と真上の空の両方が見える房の肩を明るくし、陰では細かい明暗を抑えます。[空気遠近法](shaders/atmosphere.hlsl) では、雲頂付近の薄い霞を地表霧と一緒に積分し、手前の雲と遠くの山に別々の距離を使います。

[太陽高度による変化](src/renderer.cpp) は約5度から16度の間で滑らかに切り替わります。キャプチャーの JSON にある `cloud_settings.deck_daylight` は朝焼けで 0、日中の雲海で 1、他の天候で 0 です。配置マップはそのまま使い、Classic ではこの値の変化に合わせて照明用の密度格子を更新します。

**1080p の軽量モード**　[cloud-sea-dawn-fast.cmd](cloud-sea-dawn-fast.cmd) で、朝焼けの High を 1920×1080 で起動します。`--dawn-light-cache` を指定すると、太陽方向のレイで使う雲の密度を約 22.5 MiB の追加格子に保存します。主描画と履歴修復の両方で再利用します。通常版の起動設定はそのままです。適用条件、実測 fps と画質差は [直射光用の密度キャッシュ](docs/dawn-cache.md) を参照してください。

**朝焼けの軽量化**　太陽が水平線より上で日中の係数がまだ 0 の間（太陽高度約 5.2 度まで）、通常の Classic 雲海では[専用のシェーダー](shaders/cloud_sea_dawn.hlsl)を自動で選びます。夕方も同じ条件です。照明用のレイで使わない積雲の張り出し、特殊雲、マスク、近景の変形をコンパイル時に除きます。

このうち太陽高度が約2.0～5.2度で天候が安定していると、**遠くの雲から太陽までの光学厚**を3D格子で共有します。近くの房や逆光の輪郭など、誤差が出やすい部分では元の光線追跡に戻します。直接追跡する場合の距離とサンプル数の上限は維持します。

[朝焼けの照明を軽くする理論と実装のコツ](docs/dawn-lighting.md) に、光学厚の式、格子の読み方、影が潰れる原因、飛行中の更新条件、RTX 5080での計測結果をまとめました。

履歴の再投影では風とカメラ移動を補正し、画面外に出た未計算画素は過去の色や深度を読まずに修復へ回します。修復にも主描画と同じ照明計算を使います。チェッカーの位相数、履歴の寿命、表示用 TAA は従来通りです。

雲に近づいてボクセルが有効になった場合や、マスク・特殊雲・高層の薄雲を使う場合は通常処理に戻ります。Ultra、Cumulus、`--full-cloud-lighting` も対象外です。F12 の JSON では `cloud_optimization.dawn_sea_active` が朝焼け専用シェーダー、`dawn_light_grid_active` が今回の光学厚の共有を示します。F11 または `cloud-sea-dawn.cmd --no-cloud-fast-march` で専用シェーダーを含む高速化を切り替えられます。`gpu_mean_pass_ms.temporal` は再投影、修復、雲の TAA を合計した時間です。

朝焼けは長い影を計算するので、日中より負荷が上がります。4K出力で飛行中の負荷を抑えるには、雲の細部を優先する場合は `--quality medium`、フレーム時間に余裕を持たせる場合は `--quality high --cloud-buffer quarter` を指定できます。

### 指定した場所に晴れ間を作る

[cloud-sea-gap.cmd](cloud-sea-gap.cmd) で、雲海の一部から地形を見下ろせます。[clearing.png](assets/clouds/clearing.png) をコピーし、白い背景に黒で晴れ間を描いてください。複数の場所を1枚に描けます。PNGを編集したら起動し直してください。

```powershell
.\cloud-sea.cmd --cloud-mask ".\assets\clouds\clearing.png" --cloud-mask-area -950 5100 9400 7300 --sun-elevation 30 --sun-azimuth 63
```

* `--cloud-mask-area` は中心X、中心Z、幅、奥行きの順で、すべてメートル単位です。上が +Z、右が +X です。サンプルは X=-950 m、Z=5,100 m を中心に 9,400 × 7,300 m の長方形に対応します。範囲を省略すると原点中心の10 km四方です。範囲外は通常どおりで、繰り返しません。
* 黒で雲を消し、白で残します。中間色は線形の赤チャンネルの値を密度に掛けます。アルファは使いません。厚い雲は灰色でも残るので、中心を黒く塗り、外側を白へぼかすと自然につながります。
* PNGは風と一緒に動きません。雲のある高度を通る光線に効くため、斜め上から地表を見せる場合はカメラ側にも広げてください。山に日を当てるには太陽側にも広げます。
* 体積雲・入道雲・渦・高層の薄雲とその影に適用します。地表の霧、雨粒、大気の霞は残ります。マスクを指定しないと無効です。
* **F3 → WORLD CLOUD MASK** で読み込んだ画像を、**CLOUD TRANSMITTANCE** で雲の透過率を確認できます。マスク未指定時のプレビューは白です。コマンドラインからのマスク表示は `--debug-view 40` です。

## 探索とモデルの表示

ビルド後に `start.cmd` を開くと、午後の草原と川沿いから探索を始めます。`WASD` で歩き、`Shift` で走り、右ドラッグで視点を動かします。`G` で離陸・着地し、飛行中は `E` で上昇、`Q` で下降します。`T` で時計の停止・再開、`[` / `]` で30分ずつ時刻を変更できます。

```powershell
# 地上32 mから飛行探索を始める
.\start.cmd --camera fly

# 18:12で固定した探索画面
.\out\vs\Release\CirrusEngine.exe --camera walk --time 18.2 --day-seconds 0

# glTFモデルを開始位置の9m前に置く
.\out\vs\Release\CirrusEngine.exe --model "C:\path\to\model.glb" --model-scale 1 --time 15

# 同梱の材質検証パネルで金属度を表示
.\out\vs\Release\CirrusEngine.exe --model tests/pbr-panel.gltf --debug-view 29
```

静的モデルではベースカラー、金属度、粗さ、法線、AO、発光のテクスチャを読み、地形・草木と同じディファードGGX照明を使います。対応する材質や地形タイル、歩行、時計の実装は[探索とPBRの実装ガイド](docs/exploration.md)を参照してください。

通常の雲は天候デモの密度と照明に合わせています。3D Perlin–Worleyで大きな塊を作り、Worleyの別の周波数で表面の膨らみと薄い縁を作ります。雲に入るレイ区間の細分と、地表・霧の遮蔽深度はRockstarのSIGGRAPH 2019講演を参考にしています。[雲の密度の実装](docs/implementation-guide.md#3-ノイズから最終密度を求める) · [講演スライド](docs/cloud-research.md#rockstarのsiggraph-2019講演)。

![二層の雲マップと指数雲影を導入したときの比較](docs/images/rdr2-cloud-comparison.jpg)

## 実装済み

- **ボリュメトリック雲**：球面の雲層、周期的な Perlin / Worley 3D ノイズ、細部の侵食、風・高さによるシアー、密度のレイマーチング。
- **雲の照明**　視線上の密度で透過率を積分し、太陽光と雲高度の天空光から散乱色を求めます。通常の雲海では、風とともに動く3D格子に太陽側・天空側の光学的厚さを保存し、複数の視線で共有します。
- **自然な雲影**　48 km四方のマップに透過率と遮蔽深度を保存します。雲と受光点の距離から半影の幅を決め、太陽が低いときは影を太陽の投影方向へ長くぼかします。
- **大気・散乱**：Rayleigh / Mie / オゾン吸収、太陽透過率 LUT、空の数値積分、空気遠近、影付きの高さフォグ、昼・夕方・夜。
- **天候**：晴れ・晴れ曇り・曇天・雨・嵐・雲海。滑らかな遷移、48秒の天候デモ、雲マップで位置を決める雨霧、風に流される3D雨粒、枝分かれする落雷と雲・地形・霧への照り返し、雨上がりにも残る地面の濡れ。
- **ディファードPBR**　ベースカラー・粗さ・金属度・法線・AO・発光・深度のG-buffer、GGX太陽光、草専用のシャドウマップ、SSAO、スクリーンスペース接触影、HDR合成、ACES近似トーンマップ。
- **操作・検証**：歩行・飛行カメラ、クリック可能な操作パネル、4段階の画質、デバッグ表示、風を考慮する雲の時間再投影、深度を考慮するアップサンプリング、HLSL再読み込み、PNGとGPU診断JSON。
- **雲の軽量描画**　画質に応じて2相または4相で雲グリッドを更新します。カメラと風を補正して履歴を再投影し、形や色が合わない画素をレイマーチで修復します。
- **高度の異なる雲**　薄雲・筋雲・うろこ雲を、それぞれの2D PNG・高度・濃さで定義し、通常の雲海に重ねます。
- **特殊雲**　入道雲・回転渦・レンズ雲・かなとこ雲・ロール雲・波頭雲・乳房雲。配置ファイルで最大24領域を重ねられます。

## ビルドと起動

2026-11-08版では、入道雲を261個の階層セルから焼いた128³の3Dプロファイルへ変更しました。形状と座標変形のテクスチャは全領域で共有し、追加メモリは計6MiBです。近景・側面・内部の視点と、カメラ周回の比較経路、F3の3D形状・変形ノイズ表示を追加しています。

**[実装ガイド：配置→密度→レイマーチ→散乱・影→時間再構成](docs/implementation-guide.md)** に、関数の入口、式、追加データの構成、参照資料と残る近似をまとめました。[実GPUの検証記録](docs/validation.md)も参照してください。

![3D cloud / actual GPU render](docs/images/cloud-volume-frontlit.png)

同条件の[変更前](docs/images/cloud-volume-before-frontlit.png)、[ネイティブ解像度](docs/images/cloud-volume-frontlit-full.png)、[カメラの周回記録](docs/images/cloud-volume-orbit.gif)を保存しています。形状は静的な手続きアセットで、流体による雲の成長は未実装です。

Windows 10 / 11 x64、Direct3D feature level 11_0 対応 GPU、Visual Studio 2022 の「C++ によるデスクトップ開発」、Windows SDK、CMake 3.25 以上が必要です。外部ライブラリのダウンロードは不要です。

```powershell
cmake --preset windows
cmake --build --preset release --parallel
ctest --preset release
.\build\Release\CirrusEngine.exe
```

Visual Studio ではリポジトリ直下の **`CirrusEngine.sln`** を開き、`Release | x64` または `Debug | x64` でビルドできます。CMakeの事前実行は不要です。出力は `out\vs\Release\CirrusEngine.exe`（Debug は `out\vs\Debug`）です。ソリューション全体のビルドには、C#ツール用の.NET 8 SDKとVisual Studioの「.NET デスクトップ開発」も必要です。

`Shaders` ソリューションフォルダにHLSLがまとまっています。Visual StudioのビルドはC++のリンク後にシェーダーをコピーし、各描画パスのエントリーポイントをHLSLコンパイラーで検証します。シェーダーのエラーもビルド失敗になります。

`start.cmd` をダブルクリックすると、未ビルドの場合はビルドして起動します。配布物は `cmake --install build --config Release --prefix out/CirrusEngine` で生成できます。実行ファイルと `shaders`、`assets` フォルダを一緒に配置してください。C#ツールも同梱する場合は、[テクスチャ生成ツール](#テクスチャ生成ツール)の手順で構成します。

## 操作

| 操作 | 内容 |
| --- | --- |
| 右ドラッグ | 視点を回転 |
| WASD / Shift | 徒歩または飛行移動 / 走るまたは高速飛行 |
| G / E・Q | 探索中の離陸・着地 / 飛行中の上昇・下降 |
| 1～6 | 晴れ / 晴れ曇り / 曇天 / 雨 / 嵐 / 雲海へ18秒で遷移 |
| Space | 自動天候の切り替え |
| F6 / L | 48秒の天候デモを開始・停止 / 稲妻を手動発生 |
| P / T | 天候・時計を一時停止 / 時計の進行を切り替え |
| [ / ] | 太陽時を30分変更。手動太陽モードでは高度を変更 |
| C / H | 画質を切り替え / 雲影を切り替え |
| F1 / F2 | 操作パネルの表示切り替え / 次のデバッグ表示へ（全40表示） |
| F3 | テクスチャ一覧パネルを開く・閉じる |
| F4 | 雲の形と照明を Classic / Cumulus で切り替え |
| F5 | HLSL 再読み込み。失敗時は直前のシェーダーを維持 |
| F7 | 雲のチェッカーボード描画を切り替え |
| F8 / F9 | 特殊雲のプリセットを切り替え / 選択中の雲を見渡す視点へ |
| F10 | 雲の調整パネルを開く・閉じる |
| F11 | Classic の軽量描画をオン・オフ（起動時はオン） |
| F12 / R / Esc | PNG と診断保存 / カメラ初期化 / 終了 |

左パネルで太陽時と露出、右上で天候を選べます。`--camera valley` などの雲の撮影用視点では太陽の高度と方位を手動調整できます。ノイズ生成シェーダーの編集は再起動で生成済みテクスチャへ反映されます。

## 雲のスタイル

晴天と晴れ曇りでは、同じ高さに並んだ雲底から、低く広がる積雲と何段にも盛り上がる積雲が混じって見えます。天候マップで雲ごとの広がりと雲頂の高さを決め、3Dノイズで雲頂のふくらみと雲底のほつれを付けます。**Classic** は大小の雲塊を重ね、頭上の雲の厚みから天空光の遮蔽を求めます。**Cumulus** は少ないノイズ参照で雲塊を作り、短い太陽方向のレイと雲影マップから光の届き方を近似します。

引数なしで起動すると **Classic の軽量描画** が有効です。Cumulus で起動するには `start.cmd --cloud-style cumulus` を使います。実行中は **F4** または左下の **CLASSIC [F4] / CUMULUS [F4]** で切り替えます。そのフレームで雲影と描画履歴を更新します。

`start.cmd --cloud-style classic --classic-fast` では、Classic専用の遮蔽格子を使えます。通常のClassicとCumulusでもMedium / Highは4相が既定です。左パネルの **CB2 / CB4 [F7]** に現在の位相数を表示します。[描画と遮蔽の仕組み](docs/architecture.md#classicの4相描画と遮蔽共有)

**F11** または F10 の **FAST [F11]** で、Classic の軽量描画と通常描画を切り替えられます。通常描画で起動するには `start.cmd --no-cloud-fast-march` を使います。軽量描画を明示する `--cloud-fast-march` も引き続き使えます。

軽量描画では、日中の積雲に風に乗る大小の渦を加え、太陽を向いた房と、その奥のくぼみで直射光と天空光の強さを変えます。縁の細かさを0にすると、追加の変形と陰影も消えます。

Low・Medium・Highでは、天候が安定しているときに遠景の照明を約82 km四方の格子で共有します。雲の奥ほど視線の歩幅を広げ、残りの透過率が最大2%で積分を止めます。日没や太陽付近では省略を控え、雲の内部・局所雲・雷の発光中は通常の積分に戻ります。[計算方法と追加メモリ](docs/implementation-guide.md#f11で描く積雲と遠景の照明)

## 雲を調整する

**F10** または左上の **CLOUDS [F10]** で、通常の雲海をその場で調整できます。雲量、密度、雲底高度、層の厚み、縦方向の形、雲塊の横の大きさ、縁の細かさを、ClassicとCumulusの両方で変更できます。雲量を0%にすると雲海が消えます。縁の細かさを0にすると、細かな侵食がない滑らかな輪郭になります。

動かした項目は起動中の手動値になり、他の項目は天候に従います。**RESET TO WEATHER** ですべての項目を現在の天候へ戻します。大型雲は **F8** と **CLOUD FORMATIONS** で操作できます。F12で保存される診断JSONの `cloud_settings` に、その画面で使った値が出ます。

### 薄雲・筋雲・うろこ雲

**F10 → LAYERS** で各層の中央高度 **ALTITUDE**（450～16000 m）と濃さ **AMOUNT** を調整できます。**SOLO** でその雲種だけを表示し、**ALL** で全層へ戻せます。

| 雲種 | ファイル | 初期高度 |
| --- | --- | ---: |
| 薄雲 | `veil.png` | 10500 m |
| 筋雲 | `cirrus.png` | 8300 m |
| うろこ雲 | `scales.png` | 5450 m |

薄雲は薄いベール、筋雲は風に沿う細い繊維として作成しています。うろこ雲の `scales.png` は4096×4096で、観測写真から大きめの雲片、細かい波列、青空が抜ける隙間を取り込んだ密度マップです。 [WMOの巻積雲の定義](https://cloudatlas.wmo.int/en/definition-cirrocumulus-cc.html) · [素材の出典](assets/clouds/credits.md)

### 2Dテクスチャで雲種を作る

[`assets/clouds/types.cloudlayers`](assets/clouds/types.cloudlayers) に、同時に表示する雲を1～3種類定義できます。各行には **ID、表示名、PNG、高度、濃さ、半厚、鉛直光学厚、水平タイル幅、画像形式** の順で指定します。距離の単位はmです。PNGへの相対パスは定義ファイルの場所を基準にします。

```text
# ID "表示名" PNG 高度 濃さ 半厚 光学厚 タイル幅 画像形式
my-scales "MY SCALES" "my-scales.png" 5450 1.0 65 1.4 10500 density
```

`density` はR×Aを密度として使うため、グレースケール画像をそのまま使えます。`profile` ではGで局所的な厚みを指定し、Bで中心高度を上下にずらせます。黒が薄く、白が厚くなります。青チャンネルの中間値が基準高度です。世界座標上で繰り返すため、継ぎ目のないPNGを使います。

```powershell
.\start.cmd --cloud-layer-file "C:\path\to\my.cloudlayers" --cloud-layer-only my-scales --camera fly --look 25 66
.\start.cmd --cloud-layer-only scales --camera fly --spawn 6400 4730 --look 8 53 --quality ultra --cloud-buffer full --no-checkerboard
```

**LAYERS ON / OFF** で追加層をまとめて切り替えられます。起動時に層を外すには `--no-texture-cloud-layers` を指定します。**F3** の表示35～37で、各スロットのPNGから読み込んだ密度を確認できます。

### 雲種と被覆率の地域マップ

`types.cloudlayers` の `@type_map` と `@coverage_map` は、それぞれ **PNGのパスと世界座標上のタイル幅（m）** を取ります。PNGのRチャンネルを横方向X・縦方向Zとして読みます。2枚には別々のタイル幅を指定できます。

- `layer-type.png` は黒から白へ定義ファイルの行順をたどります。標準の3種類では黒が薄雲、中間の灰色が筋雲、白がうろこ雲です。その間の値では隣接する種類を滑らかに混ぜます。
- `layer-coverage.png` は雲をどれだけ残すかを指定します。白は形状PNGの密度をそのまま使い、灰色を暗くすると薄い縁から削れ、黒で消えます。

**F3** の表示38・39で各マップを確認できます。**SOLO** は雲種を選んだ一種類に固定して、被覆率による集まり方を表示します。各マップ指定は任意で、雲種マップを省略した場合は独立した各層を重ね、被覆率マップを省略した場合は被覆率1を使います。 [Nubisの高層雲の設計・19枚目](https://media.gdcvault.com/GDC%2B2022/Speaker%2BSlides/TheReal-timeVolumetricSuperstormsOfHorizonForbiddenWest_Schneider_Andrew.pdf)

## 飛行中の近距離雲

飛行で雲層に近づくと、手前160 mの視錐台を80×44×32のボクセルに分け、散乱光と透過率を奥行き順に積み上げます。視錐台の奥から遠景のレイマーチへつなぎます。雲底と雲頂には3Dノイズで凹凸を加えます。

`start.cmd --camera fly` で飛行を始め、**E** で上昇できます。`--camera inside` は雲層付近の視点から起動します。`--no-near-cloud-voxels` は近距離ボクセルを無効にする比較用の指定です。 [近距離雲の設計](docs/architecture.md#近距離の雲ボクセル)

## 雲海に特殊雲を配置

**`cloud-formations.cmd`** を開くと、通常の雲海に大きな入道雲と渦巻き雲を置いたシーンが起動します。**F8**、または右側の **CLOUD FORMATIONS** パネルで切り替え、**F9** でプリセット位置へ視点を移動できます。渦単独では上から見下ろす視点になります。通常起動では大型雲はOFFです。

- **TOWERS**：対流セルの3D制御場を変形し、Perlin–Worleyで輪郭を削る入道雲。通常の雲頂を越える高さも描画します。
- **VORTEX**：中心の目、目の周りの高い雲、半径によって回転速度が異なる雲群。雲量の巻き込みと丸い雲塊のノイズを分け、外縁を普通の雲海へなじませます。
- **MIXED**：両方を同じ雲海に配置。入道雲の密度を加算し、渦の領域では雲海を局所的に置き換えます。
- **LENTICULAR / ANVIL / ROLL / FLUCTUS / MAMMATUS** でレンズ雲、かなとこ雲、ロール雲、波頭雲、乳房雲を選べます。
- **SHOWCASE** は7種類を使って12領域を同時に配置します。選択後に **F9** を押すと見渡せる位置へ移動します。
- **STRENGTH / SIZE / VORTEX SPIN** は強度・大きさ・渦の回転速度です。回転速度を負にすると逆回転し、0で止まります。**P** で風と回転を停止できます。

![Cloud sea with a large tower / actual GPU render](docs/images/formations-research-mixed.png)

![Rotating cloud distribution / actual GPU render](docs/images/formations-research-vortex.png)

Nubis 2017、Nubis Evolved 2022、Procedural Cloudscapes 2018の本文を参照して密度場を改修しました。[資料・参照ページ・実装対応表](docs/cloud-research.md)に採用範囲と未実装部分を記載しています。RDR2相当の画質には未達で、近距離の雲塊や成長表現には改善の余地があります。

```powershell
# 特殊雲7種類・12領域
.\out\vs\Release\CirrusEngine.exe --weather partly --formations showcase --camera formations

# 雲海＋入道雲＋渦
.\out\vs\Release\CirrusEngine.exe --weather overcast --formations mixed --camera formations

# 渦を上から見る。回転を2倍速にする
.\out\vs\Release\CirrusEngine.exe --weather overcast --formations vortex --camera vortex --formation-speed 2

# 自分で配置した領域を読み込む
.\out\vs\Release\CirrusEngine.exe --formation-file config/formations.clouds --weather overcast --camera formations
```

[`config/formations.clouds`](config/formations.clouds) は1行1領域、最大24領域です。距離・高度はm、渦の回転速度は度/秒、追加形状の向きは度です。`#`以降はコメントになります。

```text
# 種類 x z 半径 雲底高度 高さ 密度
tower -5600 7000 6200 1800 8600 1.05
# 渦は末尾に角速度[度/秒]と巻き込み強度を追加
vortex 6400 12000 7000 900 4400 0.85 2.0 1.6
# 新しい形状は末尾の向き[度]を省略可能
lenticular -5750 10500 2800 4700 1280 0.76 -20
roll -2400 15500 4200 2450 1300 0.84 9
```

ファイル指定で起動した場合、**F5** は配置とHLSLを一緒に再読み込みします。不正な行やシェーダーエラーがあれば直前の設定を保ちます。F8やパネルでプリセットへ切り替えた後は、プリセットが有効になります。任意の位置に置いた領域には飛行カメラで移動してください。

`--formation-strength 0..2`、`--formation-scale 0.5..1.6`、`--formation-speed -3..3` も指定できます。大型雲は背景と同じ密度場・照明積分・雲影を使い、渦の回転も履歴の再投影へ反映します。形状は手続き的なモデルで、雲の流体計算ではありません。[実装解説](docs/architecture.md#大型雲の領域と回転)を参照してください。

## 天候変化・雨・雷

**`weather-demo.cmd`** をダブルクリックすると、晴れ→曇り→雨→雷雨→晴れを48秒で繰り返すデモが始まります。起動中は **F6** で現在の天候から補間してデモを開始できます。**4** は雨、**5** は嵐へ18秒で遷移し、手動で天候を選ぶとデモを停止します。**L** で落雷、**P** で天候と雨粒を一時停止できます。

- 雨はカメラ周囲240×140×240m内のGPU粒子です。風と落下速度に沿って移動し、地形の後ろには描画しません。雲底より上では雨粒を抑えます。
- 雷雨では4.5～9秒間隔で雷が発生し、一つの放電が複数回光ります。世界座標の折れ線と枝を描き、雲・地面・霧・雨粒を位置に応じて照らします。
- 地面の濡れは降水量と別に更新し、雨が止んだ後はゆっくり乾きます。濡れでアルベドと粗さが変わります。
- 左パネルの **DEMO [F6] / FLASH [L]** でも操作できます。降水量・濡れ・デモ時刻を表示します。

実GPUの48秒記録を2倍速で表示したものです。

![Weather cycle / actual GPU rendering, 2x playback](docs/images/weather-demo.gif)

[晴れから雨上がりまでの静止画比較](docs/images/weather-cycle.jpg)と[落雷時の描画](docs/images/weather-lightning.png)も確認できます。

```powershell
# 雨から起動 / 落雷を0.8秒に発生させて保存
.\out\vs\Release\CirrusEngine.exe --weather rain
.\out\vs\Release\CirrusEngine.exe --weather storm --lightning-at 0.8 --headless --no-ui --capture captures/lightning.png

# 48秒のデモを24fpsで連続保存。1152枚のPNGとtimeline.csv、最後のGPU診断JSONを出力
.\out\vs\Release\CirrusEngine.exe --weather clear --weather-demo --headless --no-ui --record captures/weather-frames --frames 1152 --width 960 --height 540 --quality medium
```

`--no-rain` は雨粒、`--no-lightning` は雷光と稲妻を無効にします。`timeline.csv` には時刻・対象天候・降水量・濡れ・雷の強さ・放電番号・風の移動量を記録します。録画の既定刻みは1/24秒で、単一PNG保存の既定1/60秒とは異なります。

## テクスチャ表示

**F3** または左下の **TEXTURES [F3]** を押すと、名前をクリックして描画中のテクスチャを確認できます。フォーマット・解像度・値の意味も表示します。通常の完成画像は **FINAL COMPOSITION** です。

- Perlin-Worley、基本形状用WorleyのGBA、詳細用WorleyのRGB。
- 地域天候マップ、大気の透過率LUT、空の散乱光。
- 雲影の透過率、地形の深度シャドウマップ。
- G-bufferのアルベド、法線、粗さ、シーン深度。
- 雲の散乱光・透過率・代表距離。時間再投影の前後を比較できます。
- 空気遠近法の散乱光・透過率、地表霧の散乱光・透過率。
- 合成前の3D雨粒のHDR散乱光（表示番号22）。
- 雲の再構成マスク（23）：緑=今回計算、青=履歴、赤=修復、灰=雲層と交差しない視線。
- 入道雲の128³形状プロファイル（24）、滑らかな64³変形ベクトル（25）。どちらもXYZ断面を確認できます。
- 薄雲・筋雲・うろこ雲の水平密度マスク（35～37）。

3Dノイズを選ぶと、**X / Y / Z** ボタンで断面の向き、**SLICE POSITION** で位置を変更できます。マップの縦横比を保ち、幅1000px以上では一覧の右側に全体を表示します。小さいウィンドウでは一覧がページ分割されます。**F1** でUIを隠し、**F12** で表示中の画像をPNGに保存できます。

透過率は白が「光を通す」、黒が「光を遮る」です。深度・雲距離は見分けやすい対数距離で表示します。HDRの散乱光には表示用の露出・トーンマップを適用します。

```powershell
# Visual StudioのReleaseビルドから、Perlin-WorleyのZ断面を開く
.\out\vs\Release\CirrusEngine.exe --texture-viewer --debug-view 7 --texture-axis z --texture-slice 0.41

# 詳細WorleyのY断面を、UIなしでPNGに保存
.\out\vs\Release\CirrusEngine.exe --headless --no-ui --debug-view 8 --texture-axis y --texture-slice 0.6 --capture captures/worley-y.png
```

![Texture inspector / actual GPU rendering](docs/images/texture-inspector.png)

## テクスチャ生成ツール

**Cirrus Texture Studio** はC#のWindowsアプリです。雲の基本形状を作るPerlin–Worley、輪郭用の詳細Worley、天候マップ、雲の変位マップ、薄雲・筋雲・うろこ雲の雲層マスクを周期境界付きで生成します。シード、3Dの解像度（32³・64³・128³・256³、または基本128³と詳細256³の組み合わせ）、密度と雲量の補正を指定できます。元のGPUシェーダーと同じ用途・チャンネル構成で、シードに応じて異なる雲の分布を作ります。

エンジンで生成する3Dノイズ解像度は、基本／詳細の順にLow・Mediumが128³／128³、Highが128³／256³、Ultraが256³／256³です。画質ボタンまたはCキーで切り替えると、解像度が変わるボリュームを再生成します。`--cloud-base-resolution 128|256` と `--cloud-detail-resolution 128|256` で個別に指定できます。各テクスチャはRGBA16Fで、全ミップ込みのメモリは128³で約18 MiB、256³で約146 MiBです。外部DDSパックを読み込む場合はファイルの寸法を使い、明示した解像度だけを照合します。起動ログ、F3のテクスチャ表示、キャプチャJSONの `cloud_textures` で実際の寸法を確認できます。

1. 配布フォルダの **`TextureStudio\CirrusTextureStudio.exe`** を開きます。Visual Studioからビルドした場合は `out\vs\Release\TextureStudio` にあります。実行には **.NET 8 Desktop Runtime（x64）** が必要です。
2. **生成** を押し、X・Y・Zの断面や色チャンネルを選びます。**3×3 タイル** で繰り返しを確認でき、表示中の断面をPNGで保存できます。
3. **DDS パックを書き出す** で5つのテクスチャと生成設定を保存し、**エンジンでプレビュー** で同じパックを使った飛行ビューを開きます。

| DDS | 内容 |
| --- | --- |
| `base-noise.dds` | RGBA16Fの3Dテクスチャ。RがPerlin–Worley、G/B/Aが4/8/16セルのWorley |
| `detail-noise.dds` | RGBA16Fの3Dテクスチャ。R/G/B/Aが4/8/16/32セルのWorley |
| `weather-map.dds` | 512²のRGBA16F。R/G/B/Aが雲量・湿度・雲種・積雲の芯 |
| `cloud-displacement.dds` | 512²のRG16F。雲塊の位置を曲げる2成分の変位 |
| `cloud-layers.dds` | 512²のRGBA16F。Rが薄雲、Gが筋雲、Bがうろこ雲のマスク |

パックはDX10拡張付きの単一ミップDDSです。読み込み後にDirect3Dでミップを生成します。 [MicrosoftのDDS形式ガイド](https://learn.microsoft.com/ja-jp/windows/win32/direct3ddds/dx-graphics-dds-pguide)

コマンドラインから試す場合は、書き出したフォルダを指定します。`cloud-layers.dds` を含むパックはRGBを3層の密度へ分けて読み込みます。4ファイル構成のパックは標準のPNGを使います。`--cloud-layer-file` を指定すると、その定義のPNGが優先されます。

```powershell
.\out\CirrusEngine\CirrusEngine.exe --camera fly --cloud-textures "C:\path\to\CirrusTextures-17-xxxxxxxx"
```

.NET 8 SDKを入れた開発環境では、次の手順で同梱版を生成できます。

```powershell
cmake --preset windows -DCIRRUS_BUILD_TEXTURE_STUDIO=ON
cmake --build --preset release --parallel
cmake --install build --config Release --prefix out/CirrusEngine
```

## 再現可能な画像保存

```powershell
# 実 GPU で48フレーム描画して保存。非表示ウィンドウで Direct3D を使用。
.\build\Release\CirrusEngine.exe --headless --no-ui --capture captures/day.png --frames 48 --weather partly --debug-layer

# 横から光を受ける積雲を、画面と同じ4Kの雲バッファに保存
.\build\Release\CirrusEngine.exe --headless --no-ui --capture captures/crown-side.png --width 3840 --height 2160 --frames 32 --quality high --cloud-buffer full --checker-phases 4 --weather partly --camera clouds --sun-elevation 36 --sun-azimuth 95

# 夕景
.\build\Release\CirrusEngine.exe --headless --no-ui --capture captures/sunset.png --sun-elevation 5 --sun-azimuth -12

# 雲の上 / 雲の中
.\build\Release\CirrusEngine.exe --camera overview
.\build\Release\CirrusEngine.exe --camera inside

# 天候遷移の中間点（1秒 / 2秒）
.\build\Release\CirrusEngine.exe --headless --no-ui --capture captures/transition.png --weather clear --transition storm --transition-seconds 2 --frames 60

# 全シェーダーをソフトウェアデバイス上でコンパイル（描画検証とは別）
.\build\Release\CirrusEngine.exe --check-shaders --warp

# CPU テスト、シェーダー、49ケースの実描画、大型雲・再構成・雨・雷・天候まで検証
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/validate.ps1
```

画面と雲を一緒に高解像度化するには、`--width`・`--height` と `--cloud-buffer full` を指定します。上の積雲の例で `--width 5120 --height 2880 --no-checkerboard` にすると、5Kの全画素を毎フレーム直接レイマーチします。雲の房を作る2枚の3Dテクスチャを両方256³に固定するには、`--cloud-base-resolution 256 --cloud-detail-resolution 256` を加えます。

保存時は既定で固定刻み 1/60 秒になります。`--fixed-dt`、`--width`、`--height`、`--quality low|medium|high|ultra`、`--weather clear|partly|overcast|rain|storm|sea`、`--sun-elevation`、`--sun-azimuth`、`--exposure`、`--no-cloud-shadows` を指定できます。通常の起動は実時間で進みます。

## ハーフバッファとチェッカーボード

画面1600×900のHighでは、雲の履歴を800×450で持ちます。既定の4相では2×2画素のうち1点ずつを描き、生バッファは400×225、通常フレームの基本レイ数は90,000本（画面の1/16）です。2相では400×450に180,000本を描きます。どちらも履歴の合わない画素は追加で計算し、カメラカットや雷の発光時には雲グリッド全体を更新します。

Low / Ultraは通常2相、Medium / HighとClassic Fastは通常4相です。`--checker-phases 2` または `--checker-phases 4` で固定し、F7でON/OFFを切り替えます。`--cloud-buffer` は位相数とは独立に雲グリッドの縦横解像度を指定します。

```powershell
# 既定のHighと同じ、縦横1/2 + チェッカーボード
.\out\vs\Release\CirrusEngine.exe --quality high --cloud-buffer half

# 同じ解像度と画質で2相と4相を比較
.\out\vs\Release\CirrusEngine.exe --quality high --cloud-buffer half --checker-phases 2
.\out\vs\Release\CirrusEngine.exe --quality high --cloud-buffer half --checker-phases 4

# 全雲グリッドを毎フレーム計算する比較モード
.\out\vs\Release\CirrusEngine.exe --cloud-buffer half --no-checkerboard

# 移動時の再構成を確認 / 計算・履歴・修復マスクを表示
.\out\vs\Release\CirrusEngine.exe --camera-path pan
.\out\vs\Release\CirrusEngine.exe --texture-viewer --debug-view 23
```

実装の流れとバッファ寸法は[設計解説](docs/architecture.md#ハーフバッファとチェッカーボード)、検証結果は[実機検証](docs/validation.md)に記載しています。公開された[RDR2の大気表現の講演](https://advances.realtimerendering.com/s2019/index.htm)を参考とする独自実装で、同作品との画質一致を示すものではありません。

## FPS

2026-11-05、RTX 5080 / 1600×900 / High / ハーフバッファ / Release / VSync OFFで、当時の2相チェッカーボードをOFF/ONで各8秒×2回測定しました。120フレームのウォームアップ後のメッセージ処理・描画・Presentを含みます。

| 雲の描画 | 平均FPS（フレーム数/時間の合算） |
| --- | ---: |
| ハーフバッファ、全雲画素を毎フレーム計算 | 98.2 |
| ハーフバッファ＋チェッカーボード | **125.8（+28.2%）** |

カメラ移動と晴れ→嵐・雷を含む6秒の180フレーム比較では、RGB平均差の時間平均は0.194 / 255、最大フレームは0.416 / 255でした。雲の輪郭などに局所的な差は残ります。[計測JSON](docs/benchmarks/checkerboard.json)と[比較画像](docs/images/checkerboard.jpg)を参照してください。雷の閃光や視点切り替え中は全更新するため、同じ速度向上を保証するものではありません。

以下は前回の照明計算・キャッシュ軽量化の記録です。

2026-11-04、RTX 5080 / 1600×900 / High / Release / VSync無効で、天候対応版 `e28c51d` と軽量化版を同じ条件で比較しました。120フレームのウォームアップ後、表示込みの実時間を各8秒測定しています。

| 場面 | 軽量化前 | 軽量化後 |
| --- | ---: | ---: |
| 昼・晴れ曇り（各2回の合算） | 62.3 FPS | **100.6 FPS** |
| 嵐（雷OFF、各1回） | 68.0 FPS | **124.7 FPS** |

この2026-11-04の比較では、両版の雲解像度は800×450、視線384サンプル、光は最大12サンプル、雲影は1024²でした。隣接点での照明共有、風の移動を補正した雲影の更新分散、大気透過率LUTの再利用で計算を減らしました。[画像比較](docs/images/cloud-performance.jpg)と[計測JSON](docs/benchmarks/cloud-performance.json)を保存しています。

当時の5場面でRGB平均差は0.009～0.173 / 255でした。現行版で照明の共有を比較する場合は `--full-cloud-lighting` を指定すると、各点の太陽側積分と毎フレームの雲影生成を確認できます。基本格子と遠景格子の両方を無効にするには `--no-light-density-grid` を使います。

```powershell
# 120フレームのウォームアップ後、表示を含む実時間で測定
.\build\Release\CirrusEngine.exe --benchmark-seconds 10 --no-vsync --no-ui --quality high --benchmark-output captures/fps-high.json
```

平均FPSと95/99パーセンタイルのフレーム時間を保存します。計測は起動・初期生成・ウォームアップ・PNG保存を除きます。画面のHUDにもFPSを表示します。

![Sunset / actual GPU rendering](docs/images/sunset.png)

## 設計と現在の範囲

[コードの読み方・レイマーチングと影・散乱の解説](docs/architecture.md)と[実機での検証結果](docs/validation.md)を参照してください。C++とHLSLは処理ごとに改行し、主要な数式と描画順序に日本語コメントを付けています。描画の初版として、雲の微細形状、遠景での時間的安定性、地形の画質には改善の余地があります。RDR2 と同等の完成度を示す比較検証は行っていません。

背景の雲は単一層で、局所的な大型雲ボリュームを重ねます。多重散乱・環境光は近似です。物理的な雲の流体計算、ゲーム用のシーンエディター、アセット読込、GI、海洋描画は未実装です。雨は世界座標の粒子で描きます。大気と雲は代表深度で合成しており、雲内や雲と地形が交差する場面では完全な統合積分との差が出ます。

## 参考資料

- Fabian Bauer / Rockstar, [Creating the Atmospheric World of Red Dead Redemption 2: A Complete and Integrated Solution, SIGGRAPH 2019](https://advances.realtimerendering.com/s2019/index.htm)
- Andrew Schneider / Guerrilla, [Nubis: Authoring Real-Time Volumetric Cloudscapes with the Decima Engine, SIGGRAPH 2017](https://www.guerrilla-games.com/read/nubis-authoring-real-time-volumetric-cloudscapes-with-the-decima-engine)
- Sébastien Hillaire, [A Scalable and Production Ready Sky and Atmosphere Rendering Technique, EGSR 2020](https://sebh.github.io/publications/egsr2020.pdf)

本リポジトリのシェーダーは公開技術資料を参考にした独自実装です。ソフトウェアはMITライセンスです。素材の出典と利用条件は各クレジットに記載しています。 [MITライセンス](LICENSE) · [雲テクスチャ](assets/clouds/credits.md) · [地形と草木の素材](assets/world/credits.md) · [比較に使った雲の写真](docs/sky-study/photo-analysis/photo-analysis.md#撮影者と資料)
