// 朝夕の Classic 雲海。太陽と天空の両方を共有できなかったサンプルに対し、
// 太陽だけを格子から読めるか調べる。雲の密度や視線方向の積分は変えない。
#define CIRRUS_DAWN_SEA 1
#include "common.hlsli"

#if CIRRUS_DAWN_CACHE
#include "cloud_dawn_density.hlsli"
#endif

bool dawnSolarDepth(Texture3D<float4> atlas, float3 p, float h, float density,
                    float mu, float distance, float transmittance, out float tau)
{
    tau = 0;
    // 太陽の周囲と手前の房では、斜光が作る細かい輪郭を優先する。
    if (DawnLightRegion.z <= 0 || h <= 0 || h >= 1 || distance < 1800 || mu >= 0.991)
        return false;

    float2 material = p.xz - Wind.xy;
    float2 uv = (material - LightDensityRegion.xy) * LightDensityRegion.z + 0.5;
    float4 field = 0;
    // 有効な光路の二次モーメントは最大20²。格子を出た光路には焼き込み時に
    // 30000 が加わる。範囲外の値をクランプしたまま遮蔽として使わない。
    bool local = all(uv > 0.01) && all(uv < 0.99);
    if (local)
        field = atlas.SampleLevel(LinearClamp, float3(uv.x, lightGridSlice(h, false, LIGHT_SLICES), uv.y), 0);
    [branch]
    if (!local || field.w > 500)
    {
        uv = (material - DawnLightRegion.xy) * DawnLightRegion.z + 0.5;
        if (any(uv <= DawnLightRegion.w) || any(uv >= 1 - DawnLightRegion.w))
            return false;
        float y = lightGridSlice(h, true, LIGHT_SLICES);
        field = atlas.SampleLevel(LinearClamp, float3(uv.x, y, uv.y), 0);
    }

    // 補間した E[τ²] - E[τ]² が大きい場所は明暗の境界。
    // T が低いほど手前の雲で既に隠れているので、奥の照明だけ許容幅を広げる。
    float variance = max(0, field.w - field.x * field.x);
    float delta = density - field.z;
    float screened = 1 - smoothstep(0.025, 0.28, transmittance);
    float tolerance = 0.48 + 0.32 * field.x + 1.9 * screened;
    float confidence = 1 - smoothstep(0.976, 0.991, mu);
    tolerance *= confidence;
    if (field.w > 500 || variance > tolerance * tolerance
        || abs(delta) > (0.30 + 0.48 * screened) * confidence)
        return false;

    // 手元の密度差を75 m分だけ補う。平均光学厚からの透過率が暗くなり過ぎる分は
    // 分散に応じて最大12%まで戻す。色や視線方向の透過率には直接加算しない。
    float correction = delta * 75 * cloudExtinction() - min(0.09 * variance, 0.12 * field.x);
    tau = max(0, field.x + correction);
    return true;
}

#include "clouds.hlsl"
