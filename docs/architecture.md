# 描画コードの読み方と設計

C++側は天候・カメラ・GPUリソースと描画順序を管理し、HLSL側が雲や大気の積分を行います。距離の単位はmです。照明は線形色空間で計算し、最後に表示用の色へ変換します。

## コードを読む順序

| ファイル・関数 | 役割 |
| --- | --- |
| [`src/main.cpp`](../src/main.cpp) の `wWinMain` | ウィンドウ、入力、時間刻み、1フレームの呼び出し |
| [`src/weather.cpp`](../src/weather.cpp) の `WeatherSystem::update` | 天候の補間、風の移動量、稲妻、自動遷移 |
| [`src/renderer.cpp`](../src/renderer.cpp) の `Renderer::frame` | 雲影、地形、空、雲、再投影、大気、最終合成の順にGPU処理を呼ぶ |
| [`shaders/noise.hlsl`](../shaders/noise.hlsl) の `NoiseCS` | 起動時にPerlin-WorleyとWorleyの3Dテクスチャを生成 |
| [`shaders/common.hlsli`](../shaders/common.hlsli) の `cloudDensity` | 天候・高度・ノイズから、空間中の一点の雲密度を返す |
| [`shaders/clouds.hlsl`](../shaders/clouds.hlsl) の `CloudCS` | 視線に沿って密度と散乱光を積分する雲の本体 |
| 同ファイルの `ShadowCS` / `TemporalCS` / `RepairCS`・`PackedRepairCS` | 地面に落ちる雲影 / 雲の再構成 / 履歴不成立画素の再計算 |
| [`shaders/atmosphere.hlsl`](../shaders/atmosphere.hlsl) | 太陽透過率LUT、空、大気の遠近効果、地表霧 |
| [`shaders/scene.hlsl`](../shaders/scene.hlsl) の `CompositePS` | 地形の照明と空・雲・大気・霧を合成する |

`Renderer::frame` の番号付きコメントを入口にして、対応するHLSLへ進むと処理全体を追えます。CPUの `FrameData` とHLSLの `cbuffer Frame` は同じ配置で共有するため、片側だけフィールドを並べ替えないでください。各成分の意味と単位は `common.hlsli` にコメントしています。

## 雲のレイマーチング

1. 視線と球状の雲底・雲頂を交差させ、雲の中を通る開始・終了距離を求めます。地形の深度と100kmの上限で切り詰めます。
2. 空では大きな距離を進み、粗い雲形状に当たった区間を最大3回二分します。画質ごとの最大積分区間数と残り距離から最小ステップ幅を求めます。
3. `cloudDensity` は風で動く天候マップと3D Perlin–Worleyで雲塊を作り、Worleyの別の周波数で膨らみと縁を削ります。入道雲と渦の密度もここで合成します。
4. 雲がある点では、さらに太陽方向へ進んで自己遮蔽を求め、位相関数・天空光と合わせて照明を決めます。
5. 手前から奥へ散乱光を蓄積します。透過率が `0.005` 未満になれば終了します。太陽円盤の周囲は `0.00005` まで積分します。

積分の中心は次の関係です。`density` は雲密度、`ds` は区間長[m]、`0.006` は消散係数[1/m]、`T` はそれまでに残った透過率です。

```hlsl
float attenuation = exp(-density * cloudExtinction() * ds);
float weight = T * (1 - attenuation);
radiance += weight * lighting;
T *= attenuation;
```

雲テクスチャのRGBは蓄積した散乱光、Aは残存透過率です。一般的な不透明度とは逆で、A=1なら雲は透明です。距離メタデータには、寄与の重みで平均した雲の代表距離と地形距離を保存します。

## 雲影・地形影・散乱の違い

**雲影**は太陽側から `cloudDensity` を積分し、残存透過率と指数化した遮蔽深度をRG16Fへ保存します。範囲は48km四方、Highでは768²です。受光点の深度で影を計算し、推定半影幅に合ったミップを参照します。

**地形影**は2048²の深度シャドウマップです。65km四方の正射影と3×3の比較PCFを使います。ラスタライズ時の深度バイアスは200、傾きバイアスは1.5、比較時の追加バイアスは0.0004です。

**雲の散乱**はHenyey–Greenstein位相関数と太陽へ向かう光路の光学的厚さを使います。`single` は単一散乱、`multiple` は減衰と指向性を弱めた高次散乱の近似です。両スタイルとも雲層の中間高度で積分した上半球の天空光を受け、Classicでは上に重なる雲がその光をさらに弱めます。**大気の散乱**はRayleigh散乱・Mie散乱近似・オゾン吸収から計算します。地表霧も雲影と地形影を受け、光芒を作ります。

## 天候と風の連続性

天候は晴れから嵐までの5プリセットをsmoothstepで補間します。途中で変更された場合も、その時点の値を次の遷移の開始値にします。風の位置は毎回「平均風速×経過秒」を加算して求めるため、天候によって風速が変わっても雲が突然別の場所へ移動しません。

## 整形の方針

C++はルートの `.clang-format` で4スペース・約100桁・波括弧の改行を統一しています。Visual Studio付属のclang-format 17で `src/*.cpp`、`src/*.hpp`、`tests/*.cpp` を整形できます。HLSLは属性記法とセマンティクスを保つため手動で整えています。日本語コメントは処理の目的・単位・近似の範囲を説明します。

## 雲の軽量化

Classic では軽量描画が既定です。日中の積雲では、視線の奥ほど積分の歩幅を広げます。Low〜High では条件に応じて遠景用の照明格子も使います。F11 で切り替えるか、`--no-cloud-fast-march` で通常描画を指定できます。[積雲の形状と遠景格子の仕組み](implementation-guide.md#f11で描く積雲と遠景の照明)

LowとMediumでは、視線サンプルを区間の中点に置きます。2相で再投影する未計算画素には近傍色と透過率の範囲に小さな余裕を持たせ、位相が替わるたびに同じ履歴が切り詰められるのを抑えます。表示段階のディザも固定パターンです。

雲層から離れた視点では、天頂寄りの遠景レイのサンプル上限を地平線側の65%まで下げます。遠景の輪郭を侵食するノイズは、レイの歩幅と画素の投影幅からミップを選びます。Classicの細粒が画素内で平均化される範囲では、低周波側のサンプルで代用します。被覆率・高度と粗い形状から密度がゼロと分かる点では、残りのノイズ参照を省きます。 [Nubis（SIGGRAPH 2017、スライド95–96）](https://www.advances.realtimerendering.com/s2017/Nubis%20-%20Authoring%20Realtime%20Volumetric%20Cloudscapes%20with%20the%20Decima%20Engine%20-%20Final%20.pdf)

直接照明の積分は球面上の雲頂までの距離・画質・光学的厚さで打ち切ります。Low / Medium / Highでは先頭の光路が約188 mを超えると、すでに求めた視線側の密度を含む4点のGauss–Radau則を使い、新たな密度参照を1回節約します。Lowは遠い2区間もまとめます。照明を直接計算したときの新たな太陽側密度参照の上限は順に4 / 7 / 11回、Ultraは16回です。`--full-cloud-lighting` では6 / 8 / 12 / 16回です。[積分点と重み](implementation-guide.md#6-スキャッタリングと影)

同じ視線で隣り合う点は、太陽光路の横方向への移動と密度差が小さければ照明を共有します。直近2回の評価から光学的厚さと天空可視率の変化率を求め、現在位置まで外挿します。通常の距離上限は180 mで、暗く濃い部分だけ1.3倍に広げます。空隙で履歴を切り、光路が大きく変わる箇所は直接評価します。Cumulusでは奇数ステップのみ再利用します。通常描画のUltraと `--full-cloud-lighting` は視線上の照明を直接評価します。

通常のClassic / Cumulusで複数の視線が共有するのは、風を差し引いた座標系に置く30.72 km四方の2つの格子です。最初に192×48×192のRG16Fへ侵食後・侵食前の密度を保存し、次に128×32×128のRGBA16Fへ太陽側の光学的厚さ、天空側の光学的厚さ、局所密度、太陽側の厚さの二次モーメントを保存します。合計10.75 MiBで、必要時に確保します。太陽が動いたときは光学的厚さを更新でき、雲形・風・格子範囲の変化では密度から更新します。太陽の近く、薄い局所形状の密度差や遮蔽の分散が大きい場所、近景の変形に掛かる光路は直接積分へ戻します。大型雲や天候遷移中、低い太陽では通常格子を使いません。`--no-light-density-grid` でこの格子の効果を比較できます。[密度の生成](../shaders/cloud_light_density.hlsl) · [光学的厚さの積分](../shaders/cloud_light_integral.hlsl)

雲影マップは前回生成した投影範囲を保持し、風の移動量で参照座標を補正します。太陽の移動で影が投影面にずれる距離の許容値は通常0.5テクセル、Ultraは0.25テクセルです。雲が照らされている間、シミュレーション時間で最大0.20秒、Ultraでは0.10秒ごとに更新します。渦の動き・カメラ近くの雲の変形・範囲移動・雲層や天候の変更でも更新します。`--full-cloud-lighting` は毎フレーム更新します。

大気の太陽透過率LUTは太陽角・高度の全域を保存しており、カメラや太陽の現在角度には依存しません。エアロゾル倍率が変わったときとシェーダー再読み込み時だけ再生成します。診断JSONの `cloud_optimization` に照明共有の有効状態・雲影/LUTの更新回数・雲影の経過時間を記録します。

## ハーフバッファとチェッカーボード

雲の論理解像度はLowが画面の縦横1/4、Medium/Highが縦横1/2、Ultraが等倍です。`--cloud-buffer full|half|quarter|auto` で画質プリセットから独立して変更できます。ここでhalfは**縦横とも半分、面積は1/4**です。地形・最終合成・雨の解像度は変えません。

`Renderer::checkerPhases` が選ぶ通常スタイルの既定値はLow / Ultraで2相、Medium / Highで4相です。`--checker-phases 2|4` で固定でき、F7または `--no-checkerboard` で全画素を直接描けます。旧 `--shader-dir` の通常版は、コンパイル済み時間再構成シェーダーの履歴年齢テクスチャ（t30）を検査して対応する2相へ戻ります。

| 1600×900 / High | 雲の論理グリッド | 生バッファ | 通常フレームの基本レイ数 |
| --- | --- | --- | ---: |
| 4相（既定） | 800×450 | 400×225 | 90,000 |
| 2相 | 800×450 | 400×450 | 180,000 |
| 全画素 | 800×450 | 800×450 | 360,000 |

4相は `pixel = 2 * id + (phase & 1, phase >> 1)` で2×2のうち1画素を選びます。2相は行ごとに偶奇を逆にして `pixel.x = 2 * id.x + ((id.y + phase) & 1)`、`pixel.y = id.y` とします。奇数の幅と高さは生バッファを切り上げ、画面外の余りを除きます。基本レイ数に、履歴の修復で追加したレイが加わります。

`TemporalCS` は雲と地形の代表距離を照合し、風・局所形状の動き・前後のカメラに従って再投影します。4相の輪郭では履歴の色・深度・年齢を同じ履歴画素から読みます。動きが1論理画素以内で、現在の視線への往復投影、雲深度、年齢（最長3フレーム）、周囲の直接サンプルのRGB・透過率・地形深度がそろった場合に採用します。太陽円盤付近や判定を外れた画素は同じ `traceCloudRay` で直接描き直します。Lowはタイル単位の `RepairCS`、Medium以上の既定はGPU上で集めた座標を処理する `PackedRepairCS` を使います。 [GPU修復リストの実装](cloud-transport/program.md)

再構成マスク（t19）の下位2ビットは「今回計算 / 履歴 / 修復 / 解析的に透明」、上位ビットは履歴の年齢です。初回・リサイズ・視点や雲スタイルの切り替え・雷などで履歴が無効になると、雲グリッドを全更新します。修復の後に `CloudAntialiasCS` が独立した表示用履歴で細い輪郭を安定させます。F3の表示23、診断JSONの `cloud_reconstruction.phases`・`repair_pixels`・`history_pixels` で再構成の採用状況を確認できます。

## Classicの4相描画と遮蔽共有

`--classic-fast` のClassicは通常4相で、区間内のジッターも2×2で共有します。独自の128×24×128格子に、直接積分した太陽側の光学的厚さ・天空可視率・局所密度と分散判定用の値を保存します。32 km四方の範囲を風に追従させ、雲内部の密度と遮蔽が近いサンプル間で補間値を使います。薄い雲、逆光、近距離、天候遷移や局所形状がある場合は直接積分します。Ultraと `--full-cloud-lighting` は照明共有を無効にします。4相の表示・履歴検証は通常のClassic / Cumulusと共通です。

`--camera-path pan|cut` は移動やカットで履歴の採否を観察する経路です。panは平行移動と回転、cutは2秒ごとに谷・雲上・雲中の視点を切り替えます。

## 近距離の雲ボクセル

近い雲は、視点から前方160 mまでの視錐台を80×44×32の格子に分けます。XYは画面に沿い、Zの間隔は視点に近いほど細かくなります。`LightNearCloudCS` が各セルの雲密度を評価し、雲の散乱光源と消散係数をRGBA16Fへ書き込みます。`IntegrateNearCloudCS` が手前から奥へ積分し、各面での散乱光と透過率をRGBA16Fに、前方深度の一次モーメントをR16Fに保存します。

遠景は視錐台の奥の面からレイマーチし、既存の2相または4相の履歴で再構成します。雲に近い視点では距離に応じて歩幅を広げ、地平線で地形深度が変わっても手前のサンプル位置がずれないようにします。近距離は現在の視点の格子から読み、地形や川面が格子内にあれば、その深度までの累積値を補間します。合成色は「手前の散乱光 ＋ 手前の透過率 × 奥の色」です。雲底・雲頂の変形、視線、太陽側の自己遮蔽、雲影で同じ密度評価を使います。

雲にかかる空気遠近と霧は、透過率と不透明度で重み付けした近景・遠景の代表距離まで計算します。背景にかかる空気遠近と霧は地形や水面までの距離で計算するため、上空から見下ろしても雲の縁に地形までの霞がにじみません。日中の濃い雲と地表の雲影には、周囲から回り込む拡散光を加えます。診断JSONの `near_cloud_voxels` は格子寸法・積分する深度・更新回数を示します。格子を使ったフレームでは、最奥面の透過率の最小・最大・平均も記録します。格子生成と積分のGPU時間は `cloud_march` に含みます。

近距離の視錐台格子を積分して遠距離のレイマーチにつなぐ構成は、Rockstarの公開講演を参考にしています。 [Bauerの講演 42〜49枚目](https://advances.realtimerendering.com/s2019/slides_public_release.pptx)

## テクスチャ雲層

`assets/clouds/types.cloudlayers` は雲種のID、2D PNG、高度、濃さ、半厚、鉛直光学厚、水平タイル幅を定義します。岩や地表のテクスチャと同じWICローダーを通し、PNGの値を線形データとしてt45～t47に束縛します。R×Aが密度で、`profile` ではG/Bが柱ごとの厚みと中心高度を決めます。旧 `cloud-layers.dds` はRGBから独立した密度テクスチャに分けます。

遠景は球殻との交差区間を水平移動量に応じて分割し、各区間でテクスチャを一度読みます。設定した鉛直プロファイルは区間端の高度から解析的に積分します。HighとUltraでは隣接画素の視線を雲層の接平面に投影し、区間の水平移動を加えた異方性のフットプリントを `SampleGrad` に渡します。斜めの視線では、長く伸びる方向を平均化しつつ短い方向の細部を保ちます。LowとMediumおよび雲影では、スカラーのフットプリントからミップを選びます。近景の視錐台ボクセルと太陽の雲影も同じ密度・高度プロファイルを参照します。 [Physically Based Renderingのテクスチャサンプリング](https://pbr-book.org/4ed/Textures_and_Materials/Texture_Sampling_and_Antialiasing)

`@type_map` の値をローカルな雲種インデックスに変換し、隣接する層の光学厚を補間します。各層は定義ファイルで指定した高度にあり、別の `@coverage_map` の値 c で形状密度 d を `max(0, d - (1 - c)) / max(c, 0.0001)` へ変換します。c が0の領域は透明です。マップは形状と同じ風のオフセットを用い、雲影と視錐台も同じ密度計算を使います。遠景の短い交差区間では2枚を区間の中点で1回読み、長い区間では分割した位置ごとに読みます。

**SOLO** は選んだ雲種だけを積分する表示モードです。診断JSONの `texture_cloud_layers` に `solo` と各層の `active` が記録されます。

## 大型雲の領域と回転

`cloud_formations.hpp` の `FormationSet` は最大24個の `CloudFormation` を保持します。1領域は位置XZ・雲底高度・半径、高さ・密度・種類・シード、回転速度・巻き込み強度・傾きの3個のfloat4です。C++/HLSLで48バイトを共有します。ファイルの行数、列、値域、非有限値を読み込み時に検証し、GPU配列の範囲を越える設定を拒否します。

背景は `backgroundCloudShape` と `detailBackgroundCloud` で密度を求め、`formations.hlsli` の `compositeFormationDensity` で大型雲を重ねます。入道雲は `cloud_volume.hpp` で261個の階層セルを128³の3Dプロファイルへ焼き、GPUのt20で共有します。座標変形は64³の滑らかな周期ベクトル場t21、密度の侵食は2D変位で読み出し位置をずらしたPerlin–Worleyを使います。追加リソースは合計6MiBです。雲海と入道雲の寄与は加算します。レンズ雲・かなとこ雲・ロール雲・波頭雲・乳房雲は、局所のローカル座標で輪郭を作り同じ3Dノイズを重ねます。高度範囲と水平半径の外では追加の3Dノイズを参照しません。[実装の読み方と式](implementation-guide.md)、[参照資料と採用範囲](cloud-research.md)を参照してください。

渦は6つの半径帯の速度を連続補間してローカル座標を回転させ、skewを加えた低周波の雲量場でcoverageと雲頂を制御します。旧版の3本の対数螺旋を廃止しました。丸い塊の3Dノイズには強い静的skewを掛けず、同じ半径別の回転速度で移流します。中央の目・周囲の雲・外周の遷移を持ち、外縁は背景と連続補間します。`turns`は巻き込み強度で、帯の本数ではありません。速度変更は回転の積算位相へ加算するため、形状を瞬間的に飛ばしません。

`cloudDensitySample`は密度と、その点に寄与する雲の局所的な正規化高度を返します。通常の雲海、入道雲、渦の寄与を密度で重み付けし、天空光・雷の高度依存に使います。全領域を含む広い積分用の高さで通常雲の照明を正規化する処理は廃止しました。影や消散だけが必要な場所はfloat版の `cloudDensity` を使います。

背景の球殻と各領域の保守的AABBの交差をまとめ、視線が大型雲を通る場合だけ積分区間を広げます。AABBには球面高度の曲率と傾きの余裕を含めます。最小雲底・最大雲頂を太陽方向の自己遮蔽と雲影へも渡すので、背景の雲頂で大型雲を切りません。雲影の積分では各光線に当たる背景球殻と局所形状の区間だけを使い、背景の雲頂を境に上下へサンプルを割り振ります。

`previousCloudPosition` / `currentCloudPosition` は風の移動に加え、渦の半径別の角速度×今回の積算位相差を戻す／進める関数です。TemporalCSの再投影と距離照合で両方を使います。領域変更・強度・サイズ変更は履歴と雲影を破棄し、渦が回転している間は雲影を毎フレーム更新します。Pでシミュレーションを止めると回転位相も止まります。

設定ファイルはRendererが候補の `FormationSet` へ読み、F5ではシェーダーの候補と両方が成功してから採用します。通常の4プリセットはF8とパネルで選択できます。ファイル指定の配置は `custom` として診断JSONへ領域の寸法・密度・角速度・位相を保存します。

これは形状を制御する手続き的なボリュームです。雲の発生・上昇気流を解く流体シミュレーションではありません。複数の渦が重なる場合は配置順に雲海を補間し、局所的な回転補正を使います。標準の48km雲影アトラスの外、急速な運動、非常に大きな領域には、有限の積分回数・代表深度による近似が残ります。参照した発表の完全再現やRDR2同等の画質は保証していません。

## 雨と雷の描画

`rain.hlsl` の `RainVS` がインスタンスIDから雨粒の位置を生成し、速度と短い露光時間から細い四角形を作ります。水平移動は雲と同じ積分済みの風を使うため、風速変更で雨粒の位置が飛びません。`RainPS` はシーン距離と比較して遮蔽・交差部分のフェードを行います。

`Renderer::drawRain` は乗算済みアルファでRGBA16Fの雨バッファへ描き、CompositePSが線形色空間で合成します。雨バッファのAは不透明度です。雲バッファのAが透過率である点と区別してください。雨バッファはt18で、描画中は同じSRVを外して読み書き競合を防ぎます。GPU時間は `composite_ui` に含みます。

`WeatherSystem` は嵐の閃光イベントとシードを生成し、Rendererが視界前方の世界座標へ落雷位置を固定します。`lightning.hlsli` は20区間の主放電と2本の枝について、視線と線分の距離から芯・周囲光を描きます。地形深度で遮蔽し、雲底より上の部分は雲の透過率で減衰します。

`lightningIrradiance` は共通の光源位置から雲・霧・地表・雨へ照り返しを与えます。閃光中は雲の履歴を無効化し、明るさが残像になって残ることを抑えます。光が消えているときは分岐で追加計算を省きます。地面の濡れは約6秒の時定数で増え、乾燥は約65秒の時定数で進みます。

48秒のデモでは4秒で曇りへ、14秒で雨へ、24秒で嵐へ、36秒で雨へ、40秒で晴れへの遷移を開始します。各遷移を補間し、48秒でループします。手動変更はその時点の補間値を引き継ぎます。

## テクスチャ表示のコード

`Renderer::drawTextureInspector` が名前・解像度・説明と断面操作を描画し、`updateConstants` が `TextureInspection` に断面位置・軸・プレビュー領域を渡します。`scene.hlsl` の `textureDebugView` は、最終合成の代わりに対象のSRVを表示します。テクスチャはそのフレームで実際に使っているGPUリソースです。

| `--debug-view` | 表示内容 |
| --- | --- |
| 0 | 通常の最終合成 |
| 1 / 2 | 雲の透過率 / 雲影の透過率 |
| 3 / 4 / 21 | G-bufferの法線 / アルベド / 粗さ |
| 5 / 17 | 地表霧の散乱光 / 透過率 |
| 6 | 地域天候マップ（R=被覆率、G=湿度、B=雲形） |
| 7 / 8 / 9 | Perlin-WorleyのR / 詳細WorleyのRGB / 基本WorleyのGBA |
| 10 / 11 | 復元したシーン距離 / 地形のシャドウ深度 |
| 12 | 背景の空の散乱光 |
| 13 / 14 | 時間再投影後の雲の散乱光 / 雲の代表距離 |
| 15 / 16 | 空気遠近法の散乱光 / 透過率 |
| 18 | 大気の太陽透過率LUT |
| 19 / 20 | 時間再投影前の雲の散乱光 / 透過率 |
| 22 | 地形深度で遮蔽した3D雨粒のHDR散乱光 |
| 29 / 30 | G-bufferの金属度 / 近距離のシャドウ深度 |
| 31 | 地形・草木で隠れていない水面のマスク |

`noiseSlice` は固定する座標軸を選び、X=YZ面、Y=XZ面、Z=XY面を表示します。透過率・法線・粗さは値をそのまま表示し、HDRの散乱光だけトーンマップします。シーン距離と雲距離は `log2(1 + distance) / log2(1 + farDistance)` による表示です。地形シャドウは元の正射影深度です。

生の雲テクスチャはCompositePSのt17にだけ束縛します。CloudCSで同じテクスチャへ書き込む際のSRV/UAVの競合を避けています。最終合成0では通常の描画経路を使用し、表示選択で天候や雲の密度場は変えません。PNGと一緒に保存する診断JSONには、表示番号・名前・断面位置・軸・パネルの表示状態を記録します。

## Detailed rendering reference

The renderer is a small Windows / D3D11 executable. The CPU controls weather, camera motion, resources and pass scheduling; Shader Model 5 HLSL performs volumetric rendering. All world distances are in metres and shader radiance remains linear until the last pass.

```mermaid
flowchart TD
    W[Interpolated weather and integrated wind] --> D[Shared cloud density]
    N[Periodic Perlin and Worley volumes] --> D
    M[Regional weather texture] --> D
    D --> S[Sun-space cloud transmittance map]
    D --> C[Half-resolution cloud ray march]
    L[Atmosphere transmittance LUT] --> K[Sky integration]
    L --> C
    G[Terrain G-buffer and terrain shadow] --> F[Aerial perspective and height fog]
    S --> F
    C --> T[Wind-aware temporal reprojection]
    T --> F
    T --> O[Deferred lighting and composition]
    S --> O
    G --> O
    K --> O
    F --> O
    O --> A[ACES approximation and display gamma]
    A --> U[Controls and PNG capture]
```

## Persistent data

The base volume is 128³ RGBA16F. In red, four periodic gradient noise octaves (4, 8, 16, 32 cells) dilate a three-octave inverted Worley fBm using `PW = lerp(WorleyFBM, 1, PerlinFBM)` followed by range remapping. GBA retain the three Worley bands (4, 8, 16 cells). The 128³ RGBA16F detail volume packs four Worley bands (4, 8, 16, 32 cells), including the finest band in alpha. Both include generated mip chains. The 512² weather field stores regional coverage, humidity/precipitation modulation and cloud type. Compute shaders generate these textures at startup.

The cloud placement pass bakes a 512² two-channel map and a 1×128 height LUT from weather parameters. Two samples of a periodic 2D displacement texture shift a single 3D Perlin–Worley lookup to erode the coarse density. View rays, cloud self-shadow rays and the ground shadow map evaluate this same function. The cloud layer occupies a spherical shell above a 6,360 km planet, so near-horizon intersections use planet curvature.

## Passes

1. **Atmosphere transmittance**: 256×64 RGB LUT integrating Rayleigh, aerosol extinction and ozone to the top of the atmosphere. The LUT is refreshed for the weather-dependent aerosol coefficient.
2. **Cloud shadows** use a 48 km sun-space map. High quality uses 768². March from the light to obtain transmittance and an effective occluder depth. Store the exponential depth term for mip filtering and evaluate it at the receiver depth.
3. **Geometry** writes terrain, vegetation and models to the G-buffer and D32 depth. Exploration streams terrain tiles and draws nearby plants into an additional 2048² directional shadow map.
4. **Sky** integrates atmospheric scattering into the 320×180 view texture. Two hemisphere reductions supply ambient light at the camera and at mid-cloud altitude. The sun disk is added at full resolution during composition.
5. **Clouds** clip the primary ray against scene depth, refine intervals at the boundary and integrate front to back. A shared light volume or a procedural secondary ray estimates optical depth. Cumulus extends the short secondary ray with the cloud shadow map. The outputs carry cloud radiance, remaining transmittance and representative distance.
6. **Temporal resolve** reprojects with camera and cloud motion, checks depth, opacity and neighborhood color, then directly traces rejected pixels. Four-phase history has a three-frame age limit. The separate cloud AA pass follows repair.
7. **Aerial / fog** integrates the atmosphere to the representative cloud or geometry depth. Integrate height fog and a rain veil from the lower cloud map with cloud and terrain shadowing to produce volumetric light shafts.
8. **Deferred composition** evaluates a GGX sun and hemispherical ambient from the G-buffer, with cloud and terrain shadows. Where the river surface is visible, it combines the shaded riverbed with reflections before applying aerial perspective and fog. Reflections use the existing sky and cloud buffers and trace visible banks against the depth buffer. Cloud and aerial upsampling reject depth discontinuities. The composite uses an ACES approximation and display gamma before drawing controls.

| Quality | Cloud resolution | Distant view budget | Max. new procedural sun samples (default / full lighting) | Default phases, ordinary styles | Cloud shadow map |
| --- | --- | ---: | ---: | ---: | --- |
| Low | Quarter | 160 | 4 / 6 | 2 | 256² |
| Medium | Half | 224 | 7 / 8 | 4 | 512² |
| High | Half | 384 | 11 / 12 | 4 | 768² |
| Ultra | Full | 640 | 16 / 16 | 2 | 1536² |

All dispatch sizes round upward and shader bounds checks support odd-sized windows. Texture read/write bindings are explicitly cleared between passes. Shader reload constructs a complete candidate set before swapping it in.

## Weather and time

`WeatherSystem` captures the current interpolated state when a transition is interrupted, and blends all physical/art parameters with smoothstep. Wind velocity changes with weather, but position is the time integral of velocity; the phase never becomes `currentVelocity * absoluteTime`. A seeded adjacent-preset scheduler controls automatic weather. Lightning is also deterministic with the seed. Pausing stops simulation, while temporal sampling can still converge.

## Limits and tradeoffs

The sky has a bounded isotropic higher-order approximation, rather than a full multiple-scattering LUT solution. Cloud scattering uses a few analytic octaves rather than a path tracer. Cloud/atmosphere coupling uses the opacity-weighted cloud depth: cloud interiors and geometry intersecting clouds can show approximation artifacts. A single shadow atlas has finite coverage, and the base-plane projection is approximate near a curved horizon or terrain inside the cloud layer.

Environment irradiance is a weather-dependent hemisphere, not a dynamic probe or GI system. Rain uses procedurally instanced world-space streak billboards in a camera-centered volume, depth occlusion and an HDR scattering buffer. Lightning uses world-space line segments and local illumination; material wetness persists after precipitation. Weather presets are visual controls, not a meteorological fluid simulation. Microdetail, temporal stability during fast camera movement and cloud morphology are areas for further refinement.

## Verification boundaries

CPU weather invariants and HLSL compilation run in CI. Actual GPU rendering is checked locally with `scripts/validate.ps1`, saved PNGs, finite-value readbacks and image comparison of ground shadows enabled/disabled. GPU timestamps measure submitted rendering passes, not end-to-end presentation latency or guaranteed interactive FPS. The validation is an engineering smoke/regression suite; aesthetic parity with RDR2 has not been established.

`--benchmark-seconds` measures wall time around the window message pump, rendering and `Present` after 120 warmup frames. This captures the application frame rate including swapchain overhead; screenshots and shader/noise initialization are excluded. Average FPS uses total measured frames divided by total measured time. P95/P99 use the measured frame-time samples. The JSON records resolution, quality, VSync and adapter.
