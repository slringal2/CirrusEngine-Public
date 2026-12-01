# 雲・影・散乱・天候の実装ガイド

このエンジンは、空間中の雲密度を求める関数を共有し、視線方向には「雲の色」、太陽方向には「雲の自己遮蔽と地表の影」を積分します。C++は天候・カメラ・GPUリソースを管理し、HLSLが各サンプルの密度と光を評価します。

```mermaid
flowchart LR
    A[天候と風・カメラ] --> B[GPU定数]
    C[3D制御ボリューム] --> D[共通の雲密度]
    M[天候マップと3Dノイズ] --> D
    N[2D変位と3D Perlin-Worley] --> D
    K[空の散乱光を縮約] --> E
    B --> D
    D --> E[視線のレイマーチ]
    D --> L[密度格子・太陽と天空の光学的厚さ]
    L --> E
    D --> S[太陽方向の積分・雲影]
    S --> E
    E --> T[時間再投影・不足画素の修復]
    T --> F[地形・大気・雨と合成]
    S --> F
```

## 読む順番

| 役割 | ファイルと入口 |
|---|---|
| 大型雲の配置・設定検証 | [`cloud_formations.hpp`](../src/cloud_formations.hpp): `CloudFormation`, `readFormations` |
| 入道雲の大まかな3D形状 | [`cloud_volume.hpp`](../src/cloud_volume.hpp): `cloudControlCells`, `bakeCloudControlVolume` |
| 密度と渦の座標変換 | [`formations.hlsli`](../shaders/formations.hlsli): `sampleTowerCloud`, `compositeFormationDensity` |
| 雲の配置マップと高度LUT | [noise.hlsl](../shaders/noise.hlsl) の CloudMapCS |
| 通常の雲海・散乱の共通式 | [`common.hlsli`](../shaders/common.hlsli) の `backgroundCloudShape`、`cloudDensitySample` |
| 雲の描画・自己遮蔽・再構成 | [`clouds.hlsl`](../shaders/clouds.hlsl): `traceCloudRay`, `ShadowCS`, `TemporalCS`, `RepairCS`, `PackedRepairCS` |
| 天空光と雨霧 | [atmosphere.hlsl](../shaders/atmosphere.hlsl) の SkyAmbientCS と AerialCS |
| GPUリソースと描画順 | [`renderer.cpp`](../src/renderer.cpp): `initializeResources`, `resources`, `frame` |
| 天候の遷移・風・雷 | [`weather.cpp`](../src/weather.cpp): `WeatherSystem` |

## 1. 雲を置く

`CloudFormation`は3個のfloat4、48バイトです。位置XZ、雲底高度、半径、高さ、密度倍率、種類、seed、回転速度、巻き込み強度、傾きを保持し、最大24領域をGPUへ渡します。距離の単位はmです。

サンプル位置から積算した風の移動量を引き、領域中心を原点とする座標へ変換します。XZは領域の半径、高さは領域の高さで正規化します。これによって同じ3Dアセットを、大きさや位置が異なる入道雲へ使えます。

```text
q.xz = (world.xz - windOffset - center.xz) / radius
h    = (altitude(world) - cloudBase) / cloudHeight
```

惑星の曲率を含む`altitude`を使います。`h`は照明にも渡す局所高度です。全領域を囲むAABBの高さを通常の雲海の照明に流用しません。

## 2. 入道雲の3D形状を作る

2026-11-08版では、レイの各点で6個の解析セルを合成する方式から、起動時に作る**128³の3D制御ボリューム**へ変更しました。

`cloudControlCells`は9個の大きな形状を起点に、63個の子と189個の孫を配置します。合計261個です。大きな形状が対流柱と頂部、中くらいの形状が側面の張り出し、小さな形状が丸い突起を支えます。薄いanvilには球状の子を付けず、他の子は標準配置でほぼ球になる比率にします。固定seedなので起動ごとに形が変わりません。

各セルは有限の支持領域を持ち、領域外では厳密に0です。

```text
q = (position - cellCenter) / cellRadii
k = max(0, 1 - dot(q, q))
field += weight * k³
```

セルの範囲と交差するボクセルだけへ書き込み、最後に`field / sqrt(1 + field²)`で0～1へ収めます。テクスチャの6面は0にし、clampサンプリングが外側へ壁を伸ばすのを防ぎます。

C++で生成したfloat列を16bitへ変換し、変更不可の`R16_FLOAT`テクスチャとして登録します。形状の追加GPUメモリは **128 × 128 × 128 × 2 = 4MiB**。全ての入道雲が1枚を共有し、リサイズや各フレームで焼き直しません。`resources()`のt20へ束縛します。サンプル値は最終密度ではなく、雲が存在する大まかな3Dプロファイルです。

座標の変形には、独立した3成分を5次補間で生成する64³の周期ノイズを使います。GPUでは三線形サンプリングします。これは`RGBA16_FLOAT`、2MiBでt21へ束縛します。2枚の追加メモリは合計**6MiB**で、領域数によらず共有します。C++の形状データを変えた場合は再ビルド・再起動してください。F5はHLSLと配置設定の再読み込みです。

## 3. ノイズから最終密度を求める

`CloudMapCS`は65.536 km周期の天候マップから、被覆率を配置マップのR/Gに、雲底・雲頂の高さをB/Aに焼きます。晴天の積雲では、天候マップのAにある上昇域と、半分の周期で位置をずらした小さな上昇域を重ねます。湿度と上昇域の強さで雲の厚みを変え、ノイズの水平断面でひとつの塊に高さの違うふくらみを作ります。雲底は地域内の狭い高度範囲にそろえます。地上と航空機から見た積雲の形はこちらで比較できます。 [UBCの積雲の観測写真](https://www.eoas.ubc.ca/courses/atsc113/flying/met_concepts/01-met_concepts/01a-clouds/cumuliform.html)

`backgroundCloudShape`は風の移動量を引き、`bendConvectiveTop`で密度を読む位置を風上側へ戻します。配置マップの雲底・雲頂と3Dの形状ノイズを同じ座標で読むと、描画される雲の上部が風下へ張り出します。新しい変形は雲層の下端から13%の高さで始まり、風速、対流の強さ、場所に応じて変わります。雲頂に近づくと高さ当たりのずれを抑え、個々の膨らみを丸く保ちます。

膨らみの肩では、局所的な雲の厚みに合わせ、風向に沿った鉛直面内で参照点を回転させます。中心の高さや半径を場所ごとに変え、風下側の縁を少し薄くします。これは、発達中の積雲で観測された上昇流の傾きと巻き返しを、密度場の変形で近似したものです。 [風で傾いた積雲の写真](https://commons.wikimedia.org/wiki/File:Cumulus_congestus_slant_1.JPG) · [Damianiらによる航空機レーダー観測](https://journals.ametsoc.org/view/journals/atsc/63/5/jas3701.1.xml)

上面を少し削る`crownInset`には3DのWorleyを使い、側面からも丸いふくらみが見えるようにします。雲底では別の周波数帯のWorleyを反転して細いほつれを残します。視線・雲影・近距離ボクセルは同じ形状関数を参照します。 [Guerrillaの雲形状の解説、スライド26–36](https://advances.realtimerendering.com/s2015/The%20Real-time%20Volumetric%20Cloudscapes%20of%20Horizon%20-%20Zero%20Dawn%20-%20ARTR.pdf)

Classicは低周波の変位を加えた位置でPerlin–Worleyと中間スケールのWorleyを読み、粗い密度から表面を削ります。高周波の3Dノイズは最大2回参照し、遠景で細部が画素内に収まると1回に減ります。Cumulusは基本形状の3Dテクスチャ1回と、輪郭用の3Dテクスチャ1回で各密度サンプルを評価します。両スタイルとも、雲が存在できる高度と被覆率を先に調べて空の領域を飛ばします。

```text
threshold = 1 - coverage
density = saturate((shape - threshold) / max(coverage, 0.0001) * 2.1)
density = saturate((density - edgeErosion) / (1 - edgeErosion))
```

`sampleTowerCloud`は3D制御ボリューム、渦は雲量と1×128の高度LUTから粗い形を読みます。高度LUTのRGはしきい値、Bは侵食の柔らかさです。どちらも`erodeCloudShape`で2D変位を加えた位置のPerlin–Worleyを読み、表面を削ります。視線・自己遮蔽・雲影は合成後の密度を共有します。雨霧は`CloudMapCS`が作る被覆率マップの下層を参照します。[Rockstarの講演スライド14–18](https://advances.realtimerendering.com/s2019/slides_public_release.pptx)。

## 4. 渦を動かす

渦は雲量と雲頂を制御する低周波の場を巻き込み、内側が速く、外側が遅い6帯の速度を滑らかに補間します。中央の目、周囲の高い雲、普通の雲海へ戻る外周を持ちます。

雲量場へ掛ける強い静的なskewと、丸い塊を作る3Dノイズの回転移流を分けています。両方を強くねじると雲塊が細いチューブへ伸びるためです。`turns`は巻き込み強度で、本数の指定ではありません。

回転は絶対時刻×現在速度で作らず、`formationPhase_`へ時間差×速度を積算します。速度の変更で位相が飛ぶのを防ぎます。履歴を読むときは`previousCloudPosition`で風と半径別の回転を戻します。

## 5. レイマーチで色を求める

球面の雲層と大型雲の保守的AABBから、視線が雲を通り得る区間を求めます。地形より奥と100kmより先は積分しません。Highの遠景は最大384区間で、雲に近い視点では細かな近距離区間を加えます。粗い形状に当たった区間は同じ始点から最大3回二分して境界を細かく追い、外へ出ると大きい歩幅へ戻します。残り距離を残り回数で割った値を区間幅の下限にします。

空の区間は照明計算を省き、雲がある区間は詳細密度と照明を求めます。視線サンプルの間隔`ds`と密度から、残る透過率をBeer–Lambert則で求めます。

```text
sigma = density * 0.006
segmentT = exp(-sigma * ds)
weight = accumulatedT * (1 - segmentT)
radiance += weight * lighting
accumulatedT *= segmentT
```

透過率が0.005未満なら終了します。明るい太陽円盤の周囲では0.00005まで積分します。出力RGBは既に透過率を織り込んだ散乱光、Aは**不透明度ではなく残存透過率T**です。基本の重ね方は`cloudRGB + T * backgroundRGB`で、大気・霧は別途合成します。

## 6. スキャッタリングと影

`traceCloudRay` は各点の消散係数を `σ = 0.006 × density` [m⁻¹] として使います。照明で必要な量はカメラ方向の不透明度とは別で、そこから太陽までの光学的厚さ `τ = ∫ σ ds` です。透過率は `exp(−τ)` です。太陽が地平線付近にあるときは、各点から球面の惑星と雲頂を見る角度で光路を決めます。

### 太陽側と天空側の積分点

直接評価する `lightOpticalDepth` の基本区間は35 mから1.65倍ずつ広がります。照明共有が有効で光路が約188 mを超える場合は、先頭4区間の合計345.26 mと雲頂までの距離の小さい方を `L` とします。密度を `s/L = (0, 0.212341, 0.590533, 0.911412)` の4点で読み、重み `(0.062500, 0.328844, 0.388193, 0.220462)` で平均して `0.006 × L` を掛けます。原点の密度は視線またはボクセルですでに取得済みなので、新しい評価は3回です。このGauss–Radau則は区間内の6次多項式まで正確に積分できます。短い光路と全点照明では、先頭区間を原点と2/3地点で評価し、重み1/4・3/4で積分します。

Classicの `classicSkyVisibility` は局所天頂へ雲頂まで最大900 mを見ます。区間長を `U` とし、原点と `0.355051 U`、`0.844949 U` の密度の加重平均 `ρ̄` から、天空可視率 `exp(−0.6 × 0.006 × U × ρ̄)` を作ります。重みは順に `1/9, 0.512486, 0.376403` です。雲頂までの距離に合わせて2点を置き直すので、頂部の薄い雲も遮蔽に寄与します。

### 光を共有する格子

`Renderer::updateLightDensity` は、通常の雲海で多くのカメラレイが同じ光路を繰り返す場合に備えます。`LightDensityCS` は風に追従する192×48×192の格子へ細かい密度と粗い密度を格納します。次の `IntegratedLightCS` は、その密度で太陽方向を最大44区間、約125 mを目安に積分し、128×32×128の格子へ太陽側・天空側の光学的厚さ、局所密度、太陽側の光学的厚さの二次モーメントを保存します。[密度の生成](../shaders/cloud_light_density.hlsl) · [積分済み格子の生成](../shaders/cloud_light_integral.hlsl)

`sharedIntegratedLight` は350 mより遠い視線サンプルについて、格子の外縁、太陽円盤方向、近くの変形した雲を通る光路を避けて格子を読みます。補間された `E[τ²] − E[τ]²` が大きい点と局所密度が合わない点は直接積分します。受理した点では格子に焼いた密度との差を使い、最初の75 m相当の太陽側遮蔽と60 m相当の天空側遮蔽を補正します。Cumulusは短い自己遮蔽レイの終端で雲影マップの透過率を読み、`−log(T遠方)` を光学的厚さに加えます。積分済み格子を使うときもこの遠方の影を合成します。

### 雲頂と内部の色

`SkyAmbientCS` は2×1の天空光テクスチャを生成します。左はカメラ高度の上半球、右は雲層の中央高度で上方向に余弦重みを掛けた上半球の平均放射輝度です。ClassicとCumulusの `shadeCloud` は右側を使い、時刻を進める空では太陽が沈むと月高度と湿度に応じて弱い月光を足します。

- **Classic** は前方・後方のHenyey–Greenstein位相関数に、広いローブと等方項を加えます。太陽側の減衰はそれぞれ `exp(−τ)`、`exp(−0.45τ)`、`exp(−0.12τ)` です。天空光には雲の局所高度と天空可視率を掛けます。
- **Cumulus** は前方散乱の鋭いローブと広いローブを使い、`exp(−τ)` と `exp(−0.35τ)` で減衰させます。両スタイルとも雲の奥へ回り込む光の色を天空光と大気を透過した太陽光から求めるので、日中と夕暮れで陰の色も変わります。

### 地表・霧に落ちる雲影

`ShadowCS` は48 km四方のRG16Fマップを作ります。各光線と雲層の球殻・特殊雲の領域の交差を求め、薄層は交差順に挿入します。High（768²）の積分間隔の目標は50 m、Ultra（1536²）は25 mです。上層・通常層のサンプル数上限はHighで48・80、Ultraで80・128です。短い区間は少ない点で済み、透過率0.001未満で終了します。

Rは層全体の透過率 `T`、Gは `(1 − T) exp(10 d)` を保持します。`d` は太陽側を0、投影面を1とする代表遮蔽深度です。受光時は影を落とす雲からの距離と太陽の見かけの直径で半影を広げます。低い太陽では水平方向の投影が楕円になるため、長軸に沿った2回のミップ参照を使えます。投影面より下ではRの透過率を使います。太陽の移動・渦の回転・カメラ移動によるずれをテクセル単位で評価し、使えるマップには生成後の風移動を補正して再利用します。[描画とキャッシュの条件](architecture.md#雲の軽量化) · [Rockstarの講演と実装対応](cloud-research.md#rockstarのsiggraph-2019講演)

## 7. ハーフバッファとチェッカーボード

1600×900 / Highの既定では800×450の雲グリッドを2×2に分け、各フレーム1点を計算して400×225の生バッファに詰めます。2相に固定すると400×450です。`--checker-phases 2|4`、`--no-checkerboard` で同じ論理解像度の画素更新量を比較できます。出力と同じ解像度の全画素で照明を比較する場合は `--cloud-buffer full --no-checkerboard --full-cloud-lighting` を使います。

前フレームの色と代表距離をカメラ・風・渦の移動に合わせて再投影します。4相の輪郭では動きが1論理画素以内で、雲と地形の深度・履歴年齢・直接計算した近傍色と透過率が整合する場合に限り、最大3フレームの履歴を受け入れます。履歴が成立しなかった画素だけをLowの `RepairCS` またはMedium以上の `PackedRepairCS` が再積分し、`CloudAntialiasCS` がその結果を含めた表示を安定させます。カメラカットや雷の発光では全画素を更新します。

## 8. 天候と動作の確認

`WeatherSystem`が雲量・密度・雲底・厚み・降水量などを遷移させ、時間差を積分して風を動かします。雨霧は下層の雲マップに沿って出し、雲底から離れると薄まります。雨粒は世界座標の粒子、雷は世界座標の発光源と枝分かれした放電として描き、地形・雲・霧にも光を反映します。

```powershell
# 入道雲を近くから。光の向きを変えて凹凸を確認
.\out\vs\Release\CirrusEngine.exe --formations towers --weather overcast --camera tower-close --sun-azimuth 150
# 横から / 内部から
.\out\vs\Release\CirrusEngine.exe --formations towers --camera tower-side
.\out\vs\Release\CirrusEngine.exe --formations towers --camera tower-inside
# 3D形状の断面。最終密度のテクスチャではない
.\out\vs\Release\CirrusEngine.exe --debug-view 24 --texture-axis z --texture-slice 0.5 --texture-viewer
# 座標変形用のノイズ / カメラの周回で視差を確認
.\out\vs\Release\CirrusEngine.exe --debug-view 25 --texture-viewer
.\out\vs\Release\CirrusEngine.exe --formations mixed --weather overcast --camera-path tower-orbit
```

`F8`で大型雲を切り替え、`F9`でプリセットを見渡す視点へ移動できます。新しい近景の視点はCLIから指定し、飛行カメラでも移動できます。`F3`のテクスチャ一覧では雲の二層マップ（26）、高度LUT（27）、太陽側の遮蔽深度（28）を確認できます。

`scripts/capture-cloud-volume.ps1`で同じ時刻・カメラの画像と8秒の周回連番を生成できます。`-ReferenceShaders`には定数バッファが互換な旧HLSLのフォルダーを指定します。今回の比較元は`12bb5e4`です。実画像と誤差の内訳は[11月8日の検証記録](validation.md)に保存しています。

## 採用範囲と残る限界

3Dプロファイルをノイズで高詳細化する設計は、[Nubis³の著者公開PDF](https://d3d3g8mu99pzk9.cloudfront.net/AndrewSchneider/Nubis%20Cubed.pdf)のPDF pp.84、123–125を参照しました。発表では流体計算で育てた雲を編集してボクセルへ保存しています。本実装は独自の階層セルで形状を作っており、流体計算、圧縮SDFによる空間スキップ、発表の全照明モデルは実装していません。

ボリュームは静的な形状を共有し、風で移流します。浮力・凝結・乱流による成長は解いていません。有限の視線・光サンプル、単一の代表距離による時間再構成、近似多重散乱の限界も残ります。RDR2やNubisと同等の画質を保証するものではありません。[調査記録](cloud-research.md)と[実GPU検証](validation.md)も参照してください。
