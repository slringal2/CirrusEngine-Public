# 雲と雲影の速度・画質比較

![昼の雲、草原の影、夕方の逆光を同じカメラで撮影した新旧比較。左が変更前、右が変更後](comparison.webp)

[昼の積雲を4K原寸で見る（3840×2160）](day-4k.jpg) · [描画プログラムを読む](program.md) · [画質の検証方法と数値](quality.md) · [全測定値をJSONで開く](measurements.json)

## FPSとGPU時間

RTX 5080、Windows、Direct3D 11、Release x64。1080pの昼の積雲で、High・Classic・雲量Partly・同じカメラから各版を3回撮った。ウィンドウ表示、VSyncオフ、UI非表示、固定時間刻み1/60秒。起動後120フレームを除き、実時間5秒間の描画とPresentを含めた。

| 指標 | 変更前 | 変更後 |
| --- | ---: | ---: |
| 平均FPSの中央値 | 27.76 | 47.68 |
| 3回の平均FPSの範囲 | 27.15–28.39 | 46.78–50.77 |
| フレーム時間P95の中央値 | 45.35 ms | 27.59 ms |

次の表は別のヘッドレス計測。各112フレームのうち冒頭の解決済みGPUクエリ32件を除き、74件の平均を取った。表には3回の中央値を示す。雲関連は雲影・レイマーチ・時間再構成のGPU区間の和で、雲影区間も内訳として示す。フレームは計測したGPU区間の合計。旧版は `2386a8a` で、区間平均を取る計測処理を追加した。固定視点の昼に元の実行ファイルと同じPNGが出ることを確認した。

| 場面 | 雲関連 ms（旧 → 新） | うち雲影 ms（旧 → 新） | GPUフレーム ms（旧 → 新） |
| --- | ---: | ---: | ---: |
| 昼の積雲・High Classic | 55.11 → 28.88 | 1.22 → 0.82 | 55.48 → 29.24 |
| 時刻が進む草原の雲影・High Classic | 11.98 → 4.87 | 4.38 → 0.50 | 12.93 → 5.51 |
| 雲海の上・High Cumulus | 5.90 → 2.97 | 0.23 → 0.13 | 6.57 → 3.52 |
| 地上で視点を振る・Low Cumulus | 4.10 → 3.56 | 0.18 → 0.03 | 4.72 → 4.28 |
| 太陽高度6°の逆光・High Classic | 57.39 → 37.01 | 0.46 → 0.39 | 57.74 → 37.34 |

時刻が進む草原では、112フレーム中に影マップを描いた回数が112回から10回へ減った。Lowの地上パンでは修復リストを作る試作が遅くなった。試作で修復方式だけを切り替えるとGPUフレームは5.07 msから4.12 msに下がり、両方式のPNGのSHA-256は一致した。このため、公開版ではLowをタイル修復に切り替えた。表のLowは公開版で取り直した数値。上の雲海を見下ろす測定とは別に、雲塔内のカメラから最初の160 mを通ったあとの平均透過率は0.296だった。

## 何が画面に現れたか

昼空の同じフレームを各版のフル解像度・全照明と比較すると、上空の平均表示輝度誤差は1.57から4.00階調へ増えた。新版で `--no-light-density-grid` を付けると2.08階調になる。風ありの固定視点では強い輪郭の隣接フレーム差P95が4.28から3.28階調に下がった。960×540の診断キャプチャから元の画素で算出した値で、上の4K画像は鑑賞用の別撮り。 [範囲・輪郭マスク・時系列の詳細](quality.md)

雲影は太陽高度20°、同じ風と光の方向で、細かく積分した影マップと比較した。線形透過率の平均絶対誤差は全域で0.01085から0.00468、強い輪郭で0.08727から0.03831へ減った。細かい積分でも影マップの解像度と8ビットの診断出力は共通。 [雲影の誤差表](quality.md#雲影の透過率)

技術上の参照は、雲の密度と照明を空間内に表現したGuerrillaのHorizon向け発表、雲と霧・大気を同じ風景に合成するRockstarのRDR2向け発表。今回のテクスチャ構成、積分法、GPU時間はCirrusEngineで実装・測定したもの。GTA VIについては公開映像で見える雲頂の光、影、夕景を視覚上の参考にした。 [Nubis³](https://www.guerrilla-games.com/read/nubis-cubed) · [RDR2のSIGGRAPH講演](https://advances.realtimerendering.com/s2019/) · [GTA VIの公式映像と画像](https://www.rockstargames.com/VI/media)

## 同じ条件で動かす

Visual StudioのRelease/x64でビルドし、リポジトリ直下で実行する。最初のコマンドがウィンドウFPS、次の2つが表示画像とフル解像度の比較用。生成されるPNGには同名の診断JSONが付く。

```powershell
$exe = ".\out\vs\Release\CirrusEngine.exe"
$scene = @("--camera", "clouds", "--weather", "partly", "--quality", "high", "--fixed-dt", "0.0166666666666667", "--no-ui")
& $exe @scene --width 1920 --height 1080 --no-vsync --benchmark-seconds 5 --benchmark-output fps.json
& $exe @scene --headless --width 960 --height 540 --frames 48 --capture sky.png
& $exe @scene --headless --width 960 --height 540 --frames 48 --cloud-buffer full --no-checkerboard --full-cloud-lighting --capture sky-full.png
```
