#include "common.hlsli"

Texture3D<float> NearCloudMoment : register(t28);

// renderer.cpp がパスごとに出力テクスチャを割り当てる。
// AerialCS は背景用の大気と地表霧を u0〜u2、雲までの大気と霧を u3〜u4 に保存する。
RWTexture2D<float4> Output0 : register(u0);
RWTexture2D<float4> Output1 : register(u1);
RWTexture2D<float4> Output2 : register(u2);
RWTexture2D<float4> CloudAerialScatterOutput : register(u3);
RWTexture2D<float4> CloudAerialTransmittanceOutput : register(u4);

// 高度と太陽方向の組ごとに、大気を抜けるまでの透過率をLUTへ保存する。
[numthreads(8, 8, 1)]
void TransmittanceCS(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    Output0.GetDimensions(w, h);
    if (any(id.xy >= uint2(w, h)))
        return;
    // V の二乗で地表付近を細かく刻む。mu はその高度での天頂と太陽方向の内積。
    float2 uv = (id.xy + 0.5) / float2(w, h);
    float height = uv.y * uv.y * ATMOSPHERE_HEIGHT;
    float mu = uv.x * 2 - 1;
    float2 chartOrigin = planetCenter().xz;
    float3 p = float3(chartOrigin.x, height, chartOrigin.y);
    float3 d = float3(sqrt(saturate(1 - mu * mu)), mu, 0);
    float2 ground = sphereIntersection(p, d, PLANET_RADIUS);
    // 太陽への経路が先に地表の球と交差したときは直達光が遮られる。
    if (ground.x > 0)
    {
        Output0[id.xy] = float4(0, 0, 0, 1);
        return;
    }
    float length = sphereIntersection(p, d, PLANET_RADIUS + ATMOSPHERE_HEIGHT).y;
    float ds = length / 64;
    // 各区間の消散係数 [m⁻¹] × 区間長 [m] を足して RGB の光学的厚さを求める。
    // テクセルに保存する exp(-optical) は太陽光が大気を通り抜けて残る割合。
    float3 optical = 0;

    [loop]
    for (int i = 0; i < 64; i++)
        optical += atmosphereExtinction(atmosphericDensity(altitude(p + d * ((i + 0.5) * ds)))) * ds;

    Output0[id.xy] = float4(exp(-optical), 1);
}

// 空の背景色は32区間の大気散乱から作る。太陽円盤は最後にフル解像度で描く。
// 固定サイズのテクスチャの各画素から、そのフレームのカメラの視線を復元する。
[numthreads(8, 8, 1)]
void SkyCS(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    Output0.GetDimensions(w, h);
    if (any(id.xy >= uint2(w, h)))
        return;
    float2 uv = (id.xy + 0.5) / float2(w, h);
    float3 ray = worldRay(uv);
    // 空の積分終点は大気上端。惑星の球に当たる下向きの視線では地表まで。
    float t = sphereIntersection(CameraTime.xyz, ray, PLANET_RADIUS + ATMOSPHERE_HEIGHT).y;
    float2 ground = sphereIntersection(CameraTime.xyz, ray, PLANET_RADIUS);
    if (ground.x > 0)
        t = min(t, ground.x);
    AtmosphereResult a = integrateAtmosphere(CameraTime.xyz, ray, max(t, 0), 32);
    float night = 1 - smoothstep(-0.13, 0.02, SunDirection.y);
    float stars = pow(hash12(floor(ray.xz / max(abs(ray.y), 0.06) * 950)), 170.0) * night * 0.55;
    float3 color = a.scattering + float3(0.0004, 0.0008, 0.0016) + stars;
    float moon = 1 - smoothstep(0.0038, 0.0055, acos(clamp(dot(ray, -SunDirection.xyz), -1, 1)));
    color += float3(0.35, 0.40, 0.50) * moon * night;
    if (WorldRendering.z > 0.5)
        color = a.scattering + float3(0.0004, 0.0008, 0.0016);
    Output0[id.xy] = float4(color, 1);
}

groupshared float4 SkySum[128];

// Bauer (2019), slide 36. 放物面に空を投影した方向で散乱を評価し、1色へ並列縮約する。
[numthreads(8, 8, 2)]
void SkyAmbientCS(uint3 id : SV_GroupThreadID, uint index : SV_GroupIndex)
{
    // 円の中の2D座標を上半球の方向に戻す。円周が地平線に対応する。
    float2 disk = (id.xy + 0.5) * 0.25 - 1;
    float radiusSquared = dot(disk, disk);
    float4 sampleValue = 0;
    if (radiusSquared < 1)
    {
        float denominator = 1 + radiusSquared;
        float3 ray = float3(2 * disk.x, 1 - radiusSquared, 2 * disk.y) / denominator;
        // Ground and cloud receive different skies at dusk. Evaluate the second
        // hemisphere near the middle of the cloud layer, above the low aerosol haze.
        float3 origin = CameraTime.xyz;
        if (id.z == 1)
        {
            float height = CloudLayer.x + 0.5 * CloudLayer.y;
            float3 up = normalize(origin - planetCenter());
            origin += up * (height - altitude(origin));
        }
        float t = sphereIntersection(origin, ray, PLANET_RADIUS + ATMOSPHERE_HEIGHT).y;
        AtmosphereResult a = integrateAtmosphere(origin, ray, max(t, 0), 24);
        // 同じ円盤面積でも方向ごとの立体角が異なるため分母の二乗で補正する。
        // 太陽側をやや強く採り、RGB の重み付き合計と重みの合計を別々に保存する。
        float sunWeight = lerp(0.65, 1.35, saturate(dot(ray, SunDirection.xyz)));
        // Cosine-weighted irradiance represents the upper sky illuminating cloud tops.
        float weight = (id.z == 0 ? sunWeight : ray.y) / (denominator * denominator);
        sampleValue = float4(a.scattering * weight, weight);
    }
    SkySum[index] = sampleValue;
    GroupMemoryBarrierWithGroupSync();

    // 各段でペアを足し、同期してから次の段へ進む。最終的な重み付き平均が空の環境光になる。
    [unroll]
    for (uint stride = 32; stride != 0; stride >>= 1)
    {
        if ((index & 63u) < stride)
            SkySum[index] += SkySum[index + stride];
        GroupMemoryBarrierWithGroupSync();
    }
    if ((index & 63u) == 0)
        Output0[uint2(id.z, 0)] = float4(SkySum[index].rgb / SkySum[index].a, 1);
}

// 雲がない画素の遠方距離を混ぜないように、雲の代表距離を不透明度で重み付けする。
float2 nearbyCloudDepth(float2 uv, float scene)
{
    float2 pixel = uv * RenderSize.xy - 0.5;
    int2 base = (int2)floor(pixel);
    float2 fraction = frac(pixel);
    float opacity = 0, depth = 0, weightSum = 0;
    [unroll]
    for (int y = 0; y < 2; ++y)
        [unroll]
        for (int x = 0; x < 2; ++x)
        {
            int2 q = clamp(base + int2(x, y), 0, (int2)RenderSize.xy - 1);
            float weight = (x ? fraction.x : 1 - fraction.x) * (y ? fraction.y : 1 - fraction.y);
            float2 meta = CloudMetadata.Load(int3(q, 0));
            float depthDifference = abs(meta.y - scene) / max(scene * 0.035, 80);
            weight *= exp(-min(depthDifference, 40));
            if (meta.x > scene + 100 && scene < Atmosphere.z * 0.99)
                weight *= 0.001;
            float contribution = weight * saturate(1 - CloudTexture.Load(int3(q, 0)).a);
            opacity += contribution;
            depth += contribution * min(meta.x, scene);
            weightSum += weight;
        }
    float coverage = weightSum > 0.00001 ? saturate(opacity / weightSum) : 0;
    return float2(coverage > 0.0001 ? depth / opacity : scene, coverage);
}

[numthreads(8, 8, 1)]
void AerialCS(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    Output0.GetDimensions(w, h);
    if (any(id.xy >= uint2(w, h)))
        return;
    float2 uv = (id.xy + 0.5) / float2(w, h);
    float3 ray = worldRay(uv);
    float scene = sceneDistance(uv);
    NearCloudSample nearSample = sampleNearCloud(uv, ray, scene);
    float nearOpacity = saturate(1 - nearSample.color.a);
    float2 farCloud = nearbyCloudDepth(uv, scene);
    float nearMoment = 0;
    if (nearOpacity > 0)
        nearMoment = NearCloudMoment.SampleLevel(LinearClamp, nearSample.uv, 0)
                     * nearSample.scale / viewDepthCosine(ray);
    float farOpacity = nearSample.color.a * farCloud.y;
    float opacity = saturate(nearOpacity + farOpacity);
    // 前後の雲を同じ積分距離で着色する。奥の雲は手前の雲で減衰した分だけ寄与する。
    float cloudDistance = opacity > 0.0001
        ? min((nearMoment + farOpacity * farCloud.x) / opacity, scene) : 0;

    AtmosphereResult background;
    background.scattering = 0;
    background.transmittance = 1;
    if (scene < Atmosphere.z * 0.99)
        background = integrateAtmosphere(CameraTime.xyz, ray, min(scene, 100000), 16);

    AtmosphereResult cloudAir;
    cloudAir.scattering = 0;
    cloudAir.transmittance = 1;
    if (cloudDistance > 0)
        cloudAir = integrateAtmosphere(CameraTime.xyz, ray, min(cloudDistance, 100000), 16);

    // 地形は地形まで、雲は雲までの空気を通る。空の大気散乱は SkyCS で計算済み。
    // Reuse the receiver distance in the full-resolution bilateral resolve. Normalized
    // half precision includes the sky sentinel and remains well inside its depth tolerance.
    Output0[id.xy] = float4(background.scattering, scene / Atmosphere.z);
    Output1[id.xy] = float4(background.transmittance, 1);

    // 地表霧の積分中に雲までの値も控え、雲の奥の霧は背景のみに使う。
    float fogDistance = min(scene, 50000);
    float cloudFogDistance = min(cloudDistance, fogDistance);
    float T = 1, cloudFogT = 1;
    float3 scattering = 0, cloudFogScattering = 0;
    float phase = hg(dot(ray, SunDirection.xyz), 0.58);
    float3 skyAmbient = SkyAmbient.Load(int3(0, 0, 0)).rgb;
    // 雲海の上の湿った空気。地表霧と同じ24区間で積分し、雲より奥にある霞を
    // 手前の房へ重ねない。F10で雲を消した場合や他の天候では寄与しない。
    float haze = 0.000026 * Atmosphere.y * smoothstep(0.38, 0.90, CloudLayer.z)
                 * saturate(CloudLayer.w) * Controls.w;
    float inversion = CloudLayer.x + 0.74 * CloudLayer.y;
    float invWidth = rcp(max(300, 0.57 * CloudLayer.y));
    [loop]
    for (int i = 0; i < 24; i++)
    {
        // 高度の急変や近くの霧を細かくするため、区間幅を距離とともに広げる。
        float a = i / 24.0;
        float b = (i + 1) / 24.0;
        float start = a * a * fogDistance;
        float end = b * b * fogDistance;
        float t = 0.5 * (start + end);
        float ds = end - start;
        float3 p = CameraTime.xyz + ray * t;
        float height = altitude(p);
        float2 advected = p.xz - Wind.xy;
        // Weather.w は地表付近の消散係数 [m⁻¹]。高度 520 m で 1/e になり、風で動く天候マップでむらを付ける。
        float density = Weather.w * exp(-max(height, 0) / 520.0);
        float modulation = WeatherMap.SampleLevel(LinearWrap, advected / 65536, 1).g;
        density *= lerp(0.65, 1.35, modulation);
        [branch]
        if (haze > 0)
        {
            float altitudeOffset = (height - inversion) * invWidth;
            density += haze * exp2(-altitudeOffset * altitudeOffset) * lerp(0.68, 1.32, modulation);
        }
        if (WorldRendering.x > 0.5)
        {
            // 低い太陽で目立つ谷底の霧と、遠い丘を薄く覆う霞を足す。
            // 距離の smoothstep で徐々に効かせ、カメラに近い草原のコントラストを保つ。
            float valley = exp(-abs(height - 148) / 146);
            float lowSun = 1 - smoothstep(0.08, 0.65, max(SunDirection.y, 0));
            density += 0.000068 * valley * smoothstep(60, 520, t) * (0.38 + 0.62 * lowSun);
            float foothills = exp(-max(0, height - 200) / 930.0);
            density += 0.000049 * foothills * smoothstep(380, 1560, t);
        }
        // 降雨時は下層の雲マップから雨霧を置き、雲底から地表へ薄める。
        if (Weather.y > 0 && Controls.w > 0.5 && height < CloudLayer.x)
        {
            float placement = cloudPlacement(advected).r;
            float rainMask = smoothstep(0.47, 0.81, placement);
            float belowCloud = CloudLayer.x - height;
            float falloff = exp(-max(belowCloud, 0) / 780.0) * smoothstep(0, 160, belowCloud);
            density += 0.00038 * Weather.y * rainMask * falloff;
        }
        float segment = exp(-density * ds);
        // 直達光には太陽 → 中点の大気・雲・地形の遮蔽と前方散乱を掛ける。
        // 空の環境光と雷の光を足すので、直達光が遮られた区間にも散乱光が残る。
        float shadow = cloudShadow(p) * terrainShadow(p);
        float3 lighting = SolarExposure.rgb * sunTransmittance(p) * shadow * phase + skyAmbient * 0.25;
        lighting += lightningIrradiance(p) * 0.35;
        // (1 - segment) はこの区間の消散割合。手前の霧を通過する割合 T も掛けて足す。
        if (cloudFogDistance > start && cloudFogDistance <= end)
        {
            float partialT = exp(-density * (cloudFogDistance - start));
            cloudFogScattering = scattering + T * lighting * (1 - partialT);
            cloudFogT = T * partialT;
        }
        scattering += T * lighting * (1 - segment);
        T *= segment;
    }
    // 雲の縁では、不透明度を補間の重みに使って空や地形の距離が混ざるのを避ける。
    Output2[id.xy] = float4(scattering, T);
    CloudAerialScatterOutput[id.xy] =
        float4(cloudAir.scattering * cloudFogT + cloudFogScattering, opacity);
    CloudAerialTransmittanceOutput[id.xy] =
        float4(cloudAir.transmittance * cloudFogT, min(cloudDistance, 100000) / 100000);
}
