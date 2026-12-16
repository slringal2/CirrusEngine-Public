#include "common.hlsli"

#ifndef CIRRUS_CLASSIC_FAST
#define CIRRUS_CLASSIC_FAST 0
#endif

static const bool CLASSIC_FAST = CIRRUS_CLASSIC_FAST != 0;
static const float MAX_CLOUD_DISTANCE = 100000;
Texture3D<float4> NearCloudLighting : register(t28);
Texture3D<float4> CloudOcclusion : register(t29);
Texture2D<uint> PreviousReconstruction : register(t30);
Texture3D<float4> IntegratedLight : register(t50);
RWTexture3D<float4> CloudOcclusionOutput : register(u0);
RWTexture3D<float4> NearCloudOutput : register(u0);
RWTexture3D<float> NearCloudMomentOutput : register(u1);
RWTexture2D<float2> ShadowOutput : register(u0);
RWTexture2D<float4> CloudOutput : register(u0);
RWTexture2D<float2> MetadataOutput : register(u1);
RWTexture2D<uint> ReconstructionOutput : register(u2);

void accumulateShadow(float distance, float opticalDepth, inout float transmittance,
                      inout float shadowDepth)
{
    if (opticalDepth > 0)
    {
        if (transmittance == 1)
            shadowDepth = distance;
        transmittance *= exp(-opticalDepth);
        float tSquared = transmittance * transmittance;
        shadowDepth = lerp(shadowDepth, distance, tSquared * tSquared);
    }
}

void accumulateLayerShadows(TextureCloudHits hits, inout int next, float before,
                            float3 origin, float3 ray, float footprint,
                            inout float transmittance, inout float shadowDepth)
{
    [loop]
    while (next < hits.count && transmittance >= 0.001)
    {
        float4 hit = hits.items[next];
        if (hit.x > before)
            break;
        TextureCloudFootprint unusedPixel = (TextureCloudFootprint)0;
        float tau = textureCloudOpticalDepth(origin, ray, hit, footprint, unusedPixel, false, 6);
        accumulateShadow(hit.x, tau, transmittance, shadowDepth);
        ++next;
    }
}

// The main cloud bank follows a spherical altitude shell. Local formations have bounded
// horizontal support. A tall anvil on the far side of the map must not lengthen every light ray.
float2 shadowVolumeInterval(float3 origin, float3 ray, float distance, out float mainTop)
{
    float2 volume = float2(distance, 0);
    // Only the local near-cloud warp can introduce density outside the background layer.
    float padding = 1 + NearCloudParams.y * 430;
    float base = CloudLayer.x - padding;
    float top = CloudLayer.x + CloudLayer.y + padding;
    float2 outer = cloudShellRoots(origin, ray, top);
    mainTop = clamp(outer.x, 0, distance);
    if (CloudLayer.z > 0 && CloudLayer.w > 0)
    {
        float2 inner = cloudShellRoots(origin, ray, base);
        // The map integrates down to its receiver plane, facing into the planet. Preserve
        // both shell crossings for a tangent ray that stays above the inner sphere.
        float2 span = float2(max(0, outer.x), min(distance, outer.y));
        if (inner.y > inner.x && inner.x < span.y && inner.y >= span.y)
            span.y = max(span.x, inner.x);
        if (inner.y > inner.x && inner.x <= span.x && inner.y > span.x)
            span.x = min(span.y, inner.y);
        if (span.y > span.x)
            volume = span;
    }
    [loop]
    for (int i = 0; i < (int)FormationControls.x; ++i)
    {
        if (Formations[i].shape.y <= 0)
            continue;
        float2 hit = formationRayInterval(origin, ray, Formations[i]);
        hit = float2(max(0, hit.x), min(distance, hit.y));
        if (hit.y > hit.x)
            volume = float2(min(volume.x, hit.x), max(volume.y, hit.y));
    }
    return volume;
}

// Bauer (2019), slide 35. 太陽側から透過率で重み付けした遮蔽深度を作る。
[numthreads(8, 8, 1)]
void ShadowCS(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    ShadowOutput.GetDimensions(w, h);
    if (any(id.xy >= uint2(w, h)))
        return;
    if (SunDirection.y <= 0.015 || Controls.z < 0.5 || Controls.w < 0.5)
    {
        ShadowOutput[id.xy] = float2(1, 0);
        return;
    }
    float2 uv = (id.xy + 0.5) / float2(w, h);
    float2 xz = ShadowRegion.xy + (uv - 0.5) * ShadowRegion.z;
    // テクセルは雲影の基準平面上の XZ。そこから太陽側へ戻した点を積分の始点にする。
    float distance = cloudShadowRayLength();
    float3 origin = float3(xz.x, FormationLayer.z, xz.y) + SunDirection.xyz * distance;
    float3 ray = -SunDirection.xyz;
    // 薄い雲は交差区間で積分する。体積雲の上端まで空の区間を歩かない。
    TextureCloudHits layers = gatherTextureCloudHits(origin, ray, 0, distance);
    int nextLayer = 0;
    float mainTop;
    float2 volume = shadowVolumeInterval(origin, ray, distance, mainTop);
    float lengthInCloud = max(0, volume.y - volume.x);
    float upper = clamp(mainTop - volume.x, 0, lengthInCloud);
    float lower = lengthInCloud - upper;
    float footprint = ShadowRegion.z / ShadowRegion.w;
    // Resolution and elevation set a quadrature target. For grazing rays keep a bounded
    // budget; short local intervals use only as many samples as their projected width needs.
    // The 768 and 1536 maps resolve smaller features. A second coarse integration
    // along the sun would otherwise leave granular gaps in the transmitted shadow.
    bool fine = w >= 768;
    bool ultra = w >= 1536;
    float spacing = fine ? max(24, 0.8 * footprint) : max(65, 1.25 * footprint);
    int upperSteps = min(ultra ? 80 : (fine ? 48 : 32), (int)ceil(upper / spacing));
    int lowerSteps = min(ultra ? 128 : (fine ? 80 : 52), (int)ceil(lower / spacing));
    float upperStep = upper / max(1, upperSteps);
    float lowerStep = lower / max(1, lowerSteps);
    float transmittance = 1;
    float shadowDepth = distance;

    [loop]
    for (int i = 0; i < upperSteps + lowerSteps; i++)
    {
        float ds = i < upperSteps ? upperStep : lowerStep;
        float t = volume.x + (i < upperSteps ? (i + 0.5) * ds
                                                : upper + (i - upperSteps + 0.5) * ds);
        if (nextLayer < layers.count)
            accumulateLayerShadows(layers, nextLayer, t, origin, ray, footprint,
                                   transmittance, shadowDepth);
        if (transmittance < 0.001)
            break;
        // Band-limit the erosion to the shadow texel and the projected length of this stratum.
        float densityFootprint = max(footprint, 0.5 * ds * length(ray.xz));
        float density = cloudDensity(origin + ray * t, true, densityFootprint);
        if (density <= 0.0001)
            continue;

        // 透過率が高い間は奥側の濃い雲へ代表深度を動かす。
        accumulateShadow(t, density * cloudExtinction() * ds, transmittance, shadowDepth);
        if (transmittance < 0.001)
            break;
    }
    if (nextLayer < layers.count)
        accumulateLayerShadows(layers, nextLayer, distance, origin, ray, footprint,
                               transmittance, shadowDepth);

    // 半透明の雲を保つため透過率も保持し、指数値は遮蔽量で重み付けしてから濾過する。
    // R に層全体の透過率、G に遮蔽量 × 指数化深度を保存し、cloudShadow() で一緒に読む。
    float encodedDepth = exp(CLOUD_SHADOW_EXPONENT * shadowDepth / distance);
    ShadowOutput[id.xy] = float2(transmittance, (1 - transmittance) * encodedDepth);
}

// 太陽方向の二次レイで自己遮蔽を評価する。現在の密度は視線またはボクセルで既に求めている。
float lightOpticalDepth(float3 p, float localDensity, out float sunwardFalloff,
                        bool compact = false)
{
    sunwardFalloff = 0;
    float3 radial = p - planetCenter();
    float height = length(radial) - PLANET_RADIUS;
    float projected = dot(radial, SunDirection.xyz);
    // 日没直後は地上から見えない太陽が雲頂を照らす。雲自身の地平線から判定する。
    if (projected < 0 && projected * projected >= max(height, 0) * (2 * PLANET_RADIUS + height))
        return 0;
    float top = FormationLayer.y;
    float shellGap = max(top - height, 0) * (2 * PLANET_RADIUS + top + height);
    float root = sqrt(projected * projected + shellGap);
    float exitDistance = projected < 0 ? root - projected : shellGap / max(root + projected, 1);
    float distanceLimit = CUMULUS_CLOUDS ? lerp(1250, 5000, Weather.x) : 20000;
    float distance = min(exitDistance, distanceLimit);

    const float growth = 1.65;
    // 光路が最初の3区間を越すとき、先頭4区間を正の4点Gauss–Radau則でまとめる。
    // 原点は既知。約345 mの光路に新規3点で6次までの密度勾配を積分する。
    float nearSpan = 35 * (1 + growth + growth * growth + growth * growth * growth);
    bool combineNear = (DAWN_SEA || CloudPerformance.z > 0.5) && distance > 35 * (1 + growth + growth * growth);
    bool mergeLastSteps = CloudSampling.z > 0.5;
    int first = combineNear ? 1 : 0;
    int steps = (int)RenderSize.w - (mergeLastSteps ? 1 : 0);
    bool filterLight = CloudSampling.y > 0.5 && (DAWN_SEA || CloudPerformance.z > 0.5);
    float nearLength = min(nearSpan, distance);
    float stepLength = combineNear ? 35 * growth * growth * growth * growth : 35;
    float begin = combineNear ? nearLength * 0.0625 : 0;
    float tau = begin * localDensity * cloudExtinction();
    const float3 nodes = float3(0.212340538, 0.590533136, 0.911412040);
    const float3 cumulativeWeights = float3(0.391344320, 0.779537789, 1.0);
    [loop]
    for (int i = first; i < steps && begin < distance;)
    {
        bool nearNode = combineNear && i <= 3;
        // Preserve the sunward shoulder. Combine the coarser pairs farther down
        // the ray into one interval of the same physical length.
        bool pair = compact && !nearNode && i >= 2
                    && i + 1 < steps - (mergeLastSteps ? 1 : 0);
        float span = stepLength * (pair || (mergeLastSteps && i + 1 == steps) ? 1 + growth : 1);
        float end = min(distance, begin + span);
        bool leading = i == 0;
        float sampleDistance = lerp(begin, end, leading ? 2.0 / 3.0 : (pair ? 0.43 : 0.5));
        if (nearNode)
        {
            end = nearLength * cumulativeWeights[i - 1];
            sampleDistance = nearLength * nodes[i - 1];
        }
        float3 samplePosition = p + SunDirection.xyz * sampleDistance;
        if (!CUMULUS_CLOUDS && !nearNode && !leading)
        {
            float3 cone = float3(sin(i * 2.39996), cos(i * 2.39996), sin(i * 1.3))
                          * (sampleDistance * 0.006);
            samplePosition += cone;
        }
        float footprint = filterLight ? max(0, (end - begin - 35) * 0.65) : 0;
#if CIRRUS_DAWN_CACHE
        // 直接追跡のノード位置は保ち、密度の取得だけを3D格子に置き換える。
        float density = dawnRayDensity(samplePosition, i < 6);
#else
        float density = cloudDensity(samplePosition, CUMULUS_CLOUDS || i < 6, footprint);
#endif
        // The first solar probe already resolves the same shoulder as the eye sample.
        // Store the signed falloff over a reference 90 m. Fading very short segments
        // prevents a tiny difference at the shell boundary becoming a strong gradient.
        if (i == first)
            sunwardFalloff = clamp((localDensity - density) * 90 / max(sampleDistance, 35), -1, 1);
        // 短い光路・フル照明の最初の区間は2点則。既知の端点と2/3地点を使う。
        float meanDensity = leading ? 0.25 * localDensity + 0.75 * density : density;
        tau += meanDensity * cloudExtinction() * (end - begin);
        begin = end;
        if (!nearNode)
            stepLength *= pair ? growth * growth : growth;
        i += pair ? 2 : 1;
        if (tau > (CUMULUS_CLOUDS ? 14 : 18))
            break;
    }

    if (CUMULUS_CLOUDS)
    {
        float distantVisibility = cloudShadow(p + SunDirection.xyz * begin);
        tau -= log(max(distantVisibility, 0.0001));
    }
    return tau;
}

float crownLightWeight(float h)
{
    // The low-quality paths retain their wider filtering. A diffuse rain layer has
    // no directional crown response. The interface with the voxel view uses this too.
    if (CLASSIC_FAST || CloudSampling.y > 0.5)
        return 0;
    return cumulusAmount() * smoothstep(0.12, 0.38, h) * smoothstep(0.01, 0.12, SunDirection.y);
}

float classicSkyVisibility(float3 p, float localDensity)
{
    // 局所的な天頂までの900 mを、左端込み3点のGauss–Radau則で積分する。
    // 雲頂で積分区間を切り、残り2点を層内へ置く。定数は4次多項式までの積分に一致する。
    float3 radial = p - planetCenter();
    float radius = length(radial);
    float reach = clamp(FormationLayer.y - (radius - PLANET_RADIUS), 0, 900);
    float3 ray = radial * (reach / radius);
    float nearDensity = cloudDensity(p + ray * 0.355051026, false);
    float farDensity = cloudDensity(p + ray * 0.844948974, false);
    float meanDensity = localDensity / 9.0 + nearDensity * 0.512485826 + farDensity * 0.376403063;
    return exp(-meanDensity * reach * cloudExtinction() * 0.6);
}

// Each grid lookup provides both light integrals, the local density at bake
// time, and the second moment of solar optical depth. Thin silhouettes still get
// their exact procedural density on the primary ray.
bool sharedIntegratedLight(float3 p, float h, float density, bool filtered, float probeWeight,
                           out float2 visibility, out float falloff, out bool usedProbe)
{
    visibility = 0;
    falloff = 0;
    usedProbe = false;
    float2 uv = (p.xz - Wind.xy - LightDensityRegion.xy) * LightDensityRegion.z + 0.5;
    // 遠景の低解像度格子とは幅のある領域で連続的に混ぜる。
    // ここで粗くするのは散乱光だけ。雲の輪郭と濃度は従来の視線サンプルを使う。
    float edge = max(abs(uv.x - 0.5), abs(uv.y - 0.5));
    bool wide = filtered && HorizonLightScale > 0;
    float2 horizonUV = (uv - 0.5) * HorizonLightScale + 0.5;
    float2 testUV = wide ? horizonUV : uv;
    if (any(testUV <= 0.008) || any(testUV >= 0.992) || h <= 0 || h >= 1)
        return false;
    if (!DAWN_SEA && NearCloudParams.y > 0)
    {
        // Reject a secondary ray that could see the camera-local deformation, even
        // when the eye sample itself is outside its radius.
        float3 offset = p - CameraTime.xyz;
        float sunDistance = max(0, -dot(offset, SunDirection.xyz));
        float3 closest = offset + sunDistance * SunDirection.xyz;
        if (dot(closest, closest) < (NearCloudParams.w + 320) * (NearCloudParams.w + 320))
            return false;
    }
    float y = lightGridSlice(h, false, LIGHT_SLICES);
    float4 field = IntegratedLight.SampleLevel(LinearClamp, float3(uv.x, y, uv.y), 0);
    [branch]
    if (wide && (edge > 0.34 || field.w > 500))
    {
        float3 q = float3(horizonUV.x, lightGridSlice(h, true, LIGHT_SLICES), horizonUV.y);
        float4 distant = IntegratedLight.SampleLevel(LinearClamp, q, 0);
        // w に無効印が入った光路や、手前の格子を出た座標は混ぜない。
        float blend = field.w > 500 ? 1 : smoothstep(0.34, 0.466, edge);
        field = blend >= 1 ? distant : lerp(field, distant, blend);
        probeWeight *= 1 - blend;
    }
    float variance = max(0, field.w - field.x * field.x);
    float tolerance = 0.70 + 0.36 * field.x;
    float delta = density - field.z;
    // exp(-平均光学厚) は平均透過率より小さい。軽量モードでは分散による
    // 補正を光学厚の2割以内に制限し、遮蔽の急変と格子外は直接追跡に戻す。
    float spread = lerp(2.4, 6.0, smoothstep(0.22, 0.5, edge)) + 0.38 * field.x;
    if (filtered ? variance > min(50, spread * spread)
                 : (variance > tolerance * tolerance || abs(delta) > 0.46))
        return false;
    float correction = delta * 75;
    if (filtered)
        field.x -= min(0.15 * variance, 0.20 * field.x);
    // The primary ray already knows the local fine density. Compare it with the
    // mean on the lit side of the same lobe; the atlas carries the long light path.
    [branch]
    if (probeWeight > 0.015 && field.x < 9)
    {
        float offsetM = clamp(100 / CloudShapeTuning.x, 55, 135);
        float3 ahead = p + SunDirection.xyz * offsetM;
        float aheadH = (altitude(ahead) - CloudLayer.x) / CloudLayer.y;
        float2 aheadUV = uv + SunDirection.xz * (offsetM * LightDensityRegion.z);
        if (aheadH > 0 && aheadH < 1 && all(aheadUV > 0.008) && all(aheadUV < 0.992))
        {
            float sy = lightGridSlice(aheadH, false, LIGHT_SLICES);
            float coarseAhead = IntegratedLight.SampleLevel(
                LinearClamp, float3(aheadUV.x, sy, aheadUV.y), 0).z;
            falloff = probeWeight * (1 - smoothstep(5, 9, field.x))
                      * clamp((density - coarseAhead) * (90 / offsetM), -1, 1);
            usedProbe = true;
        }
    }
    float tau = max(0, field.x + correction * cloudExtinction());
    if (CUMULUS_CLOUDS)
    {
        float reach = integratedLightReach(p, CloudLayer.x + h * CloudLayer.y);
        tau -= log(max(cloudShadow(p + reach * SunDirection.xyz), 0.0001));
    }
    float skyTau = max(0, field.y + delta * 60 * cloudExtinction() * 0.6);
    visibility = float2(tau, exp(-skyTau));
    return true;
}

float2 cloudPhases(float mu)
{
    float single = CUMULUS_CLOUDS ? hg(mu, 0.80) : 0.85 * hg(mu, 0.70) + 0.15 * hg(mu, -0.20);
    float broad = CUMULUS_CLOUDS ? hg(mu, 0.80 * (2.0 / 3.0))
                                  : 0.85 * hg(mu, 0.35) + 0.15 * hg(mu, -0.10);
    return float2(single, broad);
}

float3 cloudSkyAmbient()
{
    // 半球プローブは太陽による大気散乱を積分する。夜は地形・夜空と同じ月の
    // 高度と湿度応答から弱い半球光を足し、雲底と雲頂の露出差を残す。
    float moonAltitude = smoothstep(0.025, 0.20, -SunDirection.y);
    float3 moonlight = float3(0.018, 0.042, 0.080) * (0.55 * WorldRendering.z * moonAltitude)
                       * lerp(1, 0.42, Weather.z);
    // 低い太陽から直接届く赤い光に対し、雲の隙間へ回り込むのは青い天空光。
    // 半球の積分値を基準に、明け方と夕暮れの層積雲での多重散乱を近似する。
    float3 ambient = SkyAmbient.Load(int3(1, 0, 0)).rgb;
    float dusk = Atmosphere.y * smoothstep(-0.075, 0.01, SunDirection.y)
                 * (1 - smoothstep(0.02, 0.22, SunDirection.y));
    float luminance = dot(ambient, float3(0.2126, 0.7152, 0.0722));
    ambient += dusk * luminance * float3(0.60, 1.65, 2.75);
    return ambient + moonlight;
}

// Probe the density change along the sun over a single lobe. The warped
// material position belongs to the same body that supplied the extinction.
float localLightSlope(BackgroundCloudSample cloud, float footprint)
{
    CloudBodySample body = cloud.body;
    if (cloud.head.density * cloud.headWeight > body.density)
        body = cloud.head;
    float scale = CloudShapeTuning.x;
    float3 offset = SunDirection.xyz * float3(scale, 0.94, scale) * (26 / max(1, scale));
    float3 uv = (body.shapePosition - float3(0, Wind.z, 0)) * 0.0022 + body.warp * 0.17;
    float lod = cloudDetailLod(max(6, footprint) * max(1, scale), 0.0022);
    float3 back = DetailNoise.SampleLevel(LinearWrap, uv - offset * 0.0022, lod).rgb;
    float3 ahead = DetailNoise.SampleLevel(LinearWrap, uv + offset * 0.0022, lod).rgb;
    return clamp(dot(back - ahead, float3(2.15, 1.15, 0.52)), -1, 1) * (1 - cloud.dilution);
}

float3 shadeCloud(float3 p, float2 cloud, float tau, float skyVisibility, float2 phases,
                  float3 skyAmbient, float sunwardFalloff, float2 response = 1)
{
    float density = cloud.x, h = cloud.y;
    float3 sunlight = SolarExposure.rgb * sunTransmittance(p) * response.x;
    // 低角度の直射光は雲頂の光が通る側に残し、陰の暖色を弱める。
    float grazing = Atmosphere.y * (1 - smoothstep(0.02, 0.20, SunDirection.y));
    sunlight *= lerp(1, 0.21 + 0.79 / (1 + tau * 1.9), grazing);
    skyAmbient *= response.y;
    // 太陽側の光路と真上の空の両方が開けた肩に白い光を残す。
    // 日陰では天空光の青みを残し、直射の暖色が奥まで回り込むのを抑える。
    float daylight = Atmosphere.w;
    float light = exp(-tau) * lerp(0.30, 1, skyVisibility);
    float3 sunTint = lerp(float3(0.90, 1.00, 1.12), 1, smoothstep(0.29, 0.58, SunDirection.y));
    sunlight *= lerp(1, sunTint * lerp(0.57, 1.48, light), daylight);
    skyAmbient *= lerp(1, float3(0.69, 0.84, 1.11) * lerp(0.60, 1.16, light), daylight);
    // The first sunward density sample is denser than the eye sample inside a
    // sheltered fold. Extra attenuation belongs in the scattered sunlight;
    // skylight still fills the pocket. Thin edges and deep interiors fade out.
    float crown = crownLightWeight(h);
    float innerShell = smoothstep(0.10, 0.9, tau) * (1 - smoothstep(3.0, 8.0, tau));
    float pocket = smoothstep(0.02, 0.48, -sunwardFalloff);
    float broadTau = tau + 0.75 * crown * saturate(CloudShapeTuning.y) * innerShell * pocket;
    // The clumpy lobe is unresolved within the transport step. Broaden its
    // effective phase as either the incoming column or the local 220 m of liquid
    // becomes optically thick. Both HG lobes integrate to one. Thin fringes keep
    // the narrow silver lining without applying a cap in display space.
    float localColumn = 220 * density * cloudExtinction();
    float broaderFraction = crown * 0.92 * (1 - exp(-tau - localColumn));
    float effectivePhase = lerp(phases.x, phases.y, broaderFraction);
    float3 lighting;
    if (CUMULUS_CLOUDS)
    {
        float backScatter = remap01(density * cloudExtinction(), 0.0015, 0.012) / PI;
        float single = max(effectivePhase, backScatter) * exp(-tau);
        float multiple = 0.53 * max(phases.y, backScatter * 0.36) * exp(-broadTau * 0.35);
        float3 ambient = skyAmbient * lerp(0.19, 0.86, exp(-tau * 0.28))
                         * lerp(1, 0.52, Weather.y);
        lighting = sunlight * (single + multiple) + ambient;
    }
    else
    {
        float single = effectivePhase * exp(-tau);
        float multiple = 0.32 * phases.y * exp(-broadTau * 0.45)
                         + 0.18 / (4 * PI) * exp(-broadTau * 0.12);
        float powder = 1 - exp(-density * 4);
        // 空と同じ半球の入射光を使う。雲底の露出と鉛直遮蔽は別々に掛ける。
        float3 ambient = skyAmbient * lerp(0.40, 1.10, h);
        ambient *= (0.12 + 0.88 * skyVisibility) * lerp(1, 0.53, Weather.y);
        lighting = sunlight * (single + multiple) * (0.85 + 0.15 * powder) + ambient;
    }
    // 厚い雲の奥には方向性を失った光が回り込む。半球の天空光と等方化した直達光を
    // 光源にすることで、夕方の雲頂と陰の部分にも同じ大気による色の変化が出る。
    // Directional light loses energy along the extra scattering path. A thick cloud
    // interior can still receive diffuse skylight from the exposed sides of the lobe.
    float3 scatteredSun = sunlight * (exp(-0.16 * tau) / (4 * PI));
    float3 diffuseIncident = lerp(skyAmbient, scatteredSun, 0.30);
    float fill = 0.25 * (1 - exp(-tau * 0.25)) * lerp(1, 0.62, Weather.y);
    lighting += diffuseIncident * fill;
    return lighting + lightningIrradiance(p) * (0.3 + 0.7 * h);
}

float3 textureCloudLighting(float3 p, float3 ray, float3 skyAmbient)
{
    // 薄層への直射は他の雲の影を受ける。空からの光と低次の散乱で透明な縁を照らす。
    float mu = dot(ray, SunDirection.xyz);
    float phase = 0.72 * hg(mu, 0.72) + 0.28 * hg(mu, 0.24);
    float visibility = cloudShadow(p);
    float3 direct = SolarExposure.rgb * sunTransmittance(p)
                    * (phase * lerp(0.28, 1, visibility) + 0.017);
    return direct + skyAmbient * 0.72 + lightningIrradiance(p) * 0.27;
}

float2 nearSliceDepth(uint z, uint slices)
{
    float2 f = float2(z, z + 1) / slices;
    return NearCloudParams.x * f * f;
}

// 視錐台の各セルに、消散で割った散乱光と単位距離あたりの消散を保存する。
[numthreads(4, 4, 4)]
void LightNearCloudCS(uint3 id : SV_DispatchThreadID)
{
    uint width, height, slices;
    NearCloudOutput.GetDimensions(width, height, slices);
    if (any(id >= uint3(width, height, slices)))
        return;
    float2 uv = (id.xy + 0.5) / float2(width, height);
    float3 ray = worldRay(uv);
    float2 depths = nearSliceDepth(id.z, slices);
    float distance = (depths.x + depths.y) * 0.5 / viewDepthCosine(ray);
    float3 p = CameraTime.xyz + ray * distance;
    float2 cloud = cloudDensitySample(p, true);
    float volumeExtinction = cloud.x >= 0.001 ? cloud.x * cloudExtinction() : 0;
    float layerExtinction = nearbyTextureCloudExtinction(p);
    float extinction = volumeExtinction + layerExtinction;
    float3 scatter = 0;
    float3 skyAmbient = cloudSkyAmbient();
    [branch]
    if (volumeExtinction > 0)
    {
        float sunwardFalloff;
        float tau = lightOpticalDepth(p, cloud.x, sunwardFalloff);
        float skyVisibility = CUMULUS_CLOUDS ? 1 : classicSkyVisibility(p, cloud.x);
        float2 phases = cloudPhases(dot(ray, SunDirection.xyz));
        scatter = shadeCloud(p, cloud, tau, skyVisibility, phases, skyAmbient, sunwardFalloff) * volumeExtinction;
    }
    [branch]
    if (layerExtinction > 0)
        scatter += layerExtinction * textureCloudLighting(p, ray, skyAmbient);
    NearCloudOutput[id] = float4(scatter / max(extinction, 1e-8), extinction);
}

// 視点側から各列を積分し、各スライス奥面での光・透過率・距離モーメントを累積する。
[numthreads(8, 8, 1)]
void IntegrateNearCloudCS(uint3 id : SV_DispatchThreadID)
{
    uint width, height, slices;
    NearCloudOutput.GetDimensions(width, height, slices);
    if (any(id.xy >= uint2(width, height)))
        return;
    float2 uv = (id.xy + 0.5) / float2(width, height);
    float inverseCosine = 1 / viewDepthCosine(worldRay(uv));
    float3 radiance = 0;
    float T = 1, moment = 0;
    [loop]
    for (uint z = 0; z < slices; ++z)
    {
        float2 depths = nearSliceDepth(z, slices);
        float4 medium = NearCloudLighting.Load(int4(id.xy, z, 0));
        float interval = (depths.y - depths.x) * inverseCosine;
        float segmentT = exp(-medium.a * interval);
        float weight = T * (1 - segmentT);
        radiance += weight * medium.rgb;
        moment += weight * (depths.x + depths.y) * 0.5;
        T *= segmentT;
        NearCloudOutput[uint3(id.xy, z)] = float4(radiance, T);
        NearCloudMomentOutput[uint3(id.xy, z)] = moment;
    }
}

float3 scaleOcclusionForVariance(float3 values)
{
    // 太陽側の光学的厚さ、天空光の可視性、密度のばらつきを一つの指標にまとめる。
    return values * float3(1, 4, 2);
}

[numthreads(4, 4, 4)]
void CloudOcclusionCS(uint3 id : SV_DispatchThreadID)
{
    uint3 size;
    CloudOcclusionOutput.GetDimensions(size.x, size.y, size.z);
    if (any(id >= size))
        return;

    float3 uvw = (id + 0.5) / float3(size);
    float2 xz = CloudOcclusionRegion.xy + Wind.xy + (uvw.xz - 0.5) * CloudOcclusionRegion.z;
    float height = CloudLayer.x + uvw.y * CloudLayer.y;
    // 高度の逆変換。planetCenter は探索カメラに追従するため、同じ曲率を使う。
    float2 radial = xz - planetCenter().xz;
    float radialSquared = dot(radial, radial);
    float radius = PLANET_RADIUS + height;
    float y = height - radialSquared / (radius + sqrt(max(radius * radius - radialSquared, 0)));
    float3 p = float3(xz.x, y, xz.y);
    float density = cloudDensity(p, true);
    if (density < 0.12)
    {
        // 空や薄い雲の近くを補間した結果は、分散の条件で直接計算へ戻す。
        CloudOcclusionOutput[id] = float4(0, 0, 0, 16);
        return;
    }

    float unusedFalloff;
    float3 values = float3(lightOpticalDepth(p, density, unusedFalloff), classicSkyVisibility(p, density), density);
    float3 scaled = scaleOcclusionForVariance(values);
    CloudOcclusionOutput[id] = float4(values, dot(scaled, scaled));
}

bool sharedCloudOcclusion(float3 p, float h, float density, out float2 visibility)
{
    visibility = 0;
    float2 xz = (p.xz - Wind.xy - CloudOcclusionRegion.xy) / CloudOcclusionRegion.z + 0.5;
    if (any(xz < 0.02) || any(xz > 0.98))
        return false;

    float4 cached = CloudOcclusion.SampleLevel(LinearClamp, float3(xz.x, h, xz.y), 0);
    float3 scaled = scaleOcclusionForVariance(cached.xyz);
    // trilinear(E[x²]) - trilinear(E[x])² が小さく、密度も近いときだけ共有する。
    float variance = max(cached.w - dot(scaled, scaled), 0);
    float tolerance = 0.18 + 0.012 * min(cached.x, 10);
    if (variance > tolerance * tolerance
        || abs(cached.z - density) > max(0.035, density * 0.15))
        return false;
    visibility = cached.xy;
    return true;
}

struct CloudRayResult
{
    // color.rgb は HDR 散乱光、color.a は残存透過率。metadata.xy は雲とシーンの距離 [m]。
    float4 color;
    float2 metadata;
};

struct CloudAccumulation
{
    float3 radiance;
    float transmittance;
    float distanceMoment;
    float weightSum;
};

void accumulateCloudSample(inout CloudAccumulation accumulated, float distance,
                           float3 lighting, float attenuation)
{
    float weight = accumulated.transmittance * (1 - attenuation);
    accumulated.radiance += weight * lighting;
    accumulated.distanceMoment += weight * distance;
    accumulated.weightSum += weight;
    accumulated.transmittance *= attenuation;
}

void accumulateTextureClouds(TextureCloudHits hits, inout int next, float before, float3 ray,
                             float3 rayDx, float3 rayDy, float3 skyAmbient, float cutoff,
                             inout CloudAccumulation accumulated)
{
#if !CIRRUS_DAWN_SEA
    [loop]
    while (next < hits.count && accumulated.transmittance >= cutoff)
    {
        float4 hit = hits.items[next];
        if (hit.x > before)
            break;
        float footprint = hit.x * 1.1 / RenderSize.y / max(abs(ray.y), 0.18);
        bool anisotropic = CloudSampling.y < 0.5;
        TextureCloudFootprint pixel = (TextureCloudFootprint)0;
        if (anisotropic)
            pixel = projectTextureCloudFootprint(CameraTime.xyz, ray, hit.x, rayDx, rayDy);
        float tau = textureCloudOpticalDepth(CameraTime.xyz, ray, hit, footprint, pixel, anisotropic, 14);
        // 最大描画距離に近い薄層を自然に空へつなぐ。
        tau *= 1 - smoothstep(72000, MAX_CLOUD_DISTANCE, hit.x);
        if (tau > 0.00001)
        {
            float3 p = CameraTime.xyz + ray * hit.x;
            accumulateCloudSample(accumulated, hit.x, textureCloudLighting(p, ray, skyAmbient),
                                  exp(-tau));
        }
        ++next;
    }
#endif
}

// 地形と視錐台の奥面で切った遠景雲の区間。
float2 cloudSegment(float3 ray, float scene)
{
    float margin = DAWN_SEA ? 0 : 430 * NearCloudParams.y;
    float2 outer = cloudShellRoots(CameraTime.xyz, ray, CloudLayer.x + CloudLayer.y + margin);
    float2 inner = cloudShellRoots(CameraTime.xyz, ray, CloudLayer.x - margin);
    float firstDistance = DAWN_SEA ? 0 : nearCloudRayEnd(ray);
    float lastDistance = min(scene, MAX_CLOUD_DISTANCE);
    float start = max(outer.x, firstDistance), end = min(outer.y, lastDistance);
    if (inner.y > inner.x)
    {
        // 内球に入る手前と、反対側で雲層に戻る区間の両方を候補に残す。
        float before = min(end, inner.x);
        float after = max(start, inner.y);
        if (before <= start)
            start = after;
        else if (after >= end)
            end = before;
    }
    bool hit = end > start && CloudLayer.z > 0 && CloudLayer.w > 0;
    if (!hit)
        end = start;
    if (DAWN_SEA)
        return float2(start, end);
    [loop]
    for (int i = 0; i < (int)FormationControls.x; ++i)
    {
        if (Formations[i].shape.y <= 0)
            continue;
        float2 extra = formationRayInterval(CameraTime.xyz, ray, Formations[i]);
        extra.x = max(extra.x, firstDistance);
        extra.y = min(extra.y, lastDistance);
        if (extra.y > extra.x)
        {
            start = hit ? min(start, extra.x) : extra.x;
            end = hit ? max(end, extra.y) : extra.y;
            hit = true;
        }
    }
    return float2(start, end);
}

// 風と共に動く細かな渦。大きな流れで細かい渦の位置をずらし、
// 単一波長が並ぶのを避ける。遠景では画素の投影幅に合わせて小さい方から消す。
float3 cloudSurfaceOffset(float3 p, float h, float pixelWidth, float amount)
{
    float scale = CloudShapeTuning.x;
    float width = pixelWidth * max(1, scale);
    float weight = amount * smoothstep(0.10, 0.40, h) * (1 - smoothstep(0.88, 1, h));
    weight *= 1 - smoothstep(14, 52, width);
    float3 material = (p - float3(Wind.x, Wind.z, Wind.y)) * scale;
    float3 outer = CloudWarpVolume.SampleLevel(LinearWrap, material * 0.00271, 0).rgb - 0.5;
    float3 inner = CloudWarpVolume.SampleLevel(LinearWrap,
        material.yzx * 0.0071 + outer.zxy * 0.23, 0).rgb - 0.5;
    return weight / scale * (114 * outer + 46 * inner * (1 - smoothstep(6, 22, width)));
}

float coarseCloudStep(float3 p, float distance, float surface, out float height,
                      out float h, out BackgroundCloudSample background, out float mask)
{
    height = altitude(p);
    h = (height - CloudLayer.x) / CloudLayer.y;
    // 変位を密度の検索座標に限定する。消散の積分距離と光の格子は物理位置のまま。
    // 空区間の大きな歩幅で雲頂が消えないように、ここでは画素の投影幅だけを見る。
    float pixelWidth = distance * 1.1 / RenderSize.y;
    float3 shapePoint = p;
    float sampleH = h;
    [branch]
    if (surface > 0 && h > 0.10 && pixelWidth < 52)
    {
        // SEA BLEND を上げるほど、低い面の渦を弱めて高い房に集める。
        float broad = 0.60 + 0.40 * smoothstep(0.38, 0.64, h);
        float crests = smoothstep(0.46, 0.70, h);
        float strength = lerp(1, broad * (1 - CloudSeaBlend) + crests * CloudSeaBlend, Atmosphere.y);
        shapePoint += cloudSurfaceOffset(p, h, pixelWidth, surface * strength);
        sampleH = (altitude(shapePoint) - CloudLayer.x) / CloudLayer.y;
    }
    background = sampleBackgroundCloud(shapePoint, sampleH, true, pixelWidth);
    float density = background.density * CloudLayer.w;
    // 実際の光路上でマスクを1回読み、粗い判定と細部の積分で共有する。
    mask = cloudMaskAt(p.xz);
    return compositeFormationDensity(p, height, h, false, density).x * mask;
}

// 8点の重心が画素の中心となるサブピクセル列。チェッカー1周ごとに次の点へ進める。
// 地形とUIは通常の投影を使い、雲の視線だけにオフセットを加える。
float2 cloudSubpixelOffset()
{
    if (CloudSampling.w < 0.5 || PreviousWind.w < 0.5)
        return 0;
    static const float2 offsets[8] = {
        float2(1, -3), float2(-1, 3), float2(5, 1), float2(-3, -5),
        float2(-5, 5), float2(-7, -1), float2(3, 7), float2(7, -7)
    };
    uint phase = ((uint)CloudSampling.w - 1u) & 7u;
    return offsets[phase] * (1.0 / 16.0) * min(rcp(RenderSize.xy), 1.5 * Resolution.zw);
}

// 通常描画と、履歴が使えない画素の修復で同じ積分を使う。
CloudRayResult traceCloudRay(uint2 pixel)
{
    float2 centerUV = (pixel + 0.5) / RenderSize.xy;
    float2 uv = centerUV + cloudSubpixelOffset();
    float3 ray = worldRay(uv);
    float scene = sceneDistance(centerUV);
    CloudRayResult result;
    // 雲がない画素は散乱光 0、透過率 1。背景色がそのまま通る初期値。
    result.color = float4(0, 0, 0, 1);
    result.metadata = float2(Atmosphere.z, scene);

    if (Controls.w < 0.5)
        return result;

    // 体積雲と薄層を別々に交差判定し、地形・川面・視錐台の奥面で切る。
    float2 interval = cloudSegment(ray, scene);
    float start = interval.x, end = interval.y;
    TextureCloudHits layers = (TextureCloudHits)0;
    if (!DAWN_SEA)
        layers = gatherTextureCloudHits(CameraTime.xyz, ray, nearCloudRayEnd(ray),
                                        min(scene, MAX_CLOUD_DISTANCE));
    if (end <= start && layers.count == 0)
        return result;
    int nextLayer = 0;

    bool stableSampling = CloudSampling.y > 0.5;
    float3 rayDx = 0, rayDy = 0;
    if (layers.count > 0 && !stableSampling)
    {
        float2 pixelSize = rcp(RenderSize.xy);
        rayDx = worldRay(uv + float2(pixelSize.x, 0)) - ray;
        rayDy = worldRay(uv + float2(0, pixelSize.y)) - ray;
    }
    int distantSteps = (int)RenderSize.z;
    // 視錐台のすぐ先も小さな歩幅で進み、近い雲塊から遠景へつなぐ。
    bool nearView = !DAWN_SEA && (NearCloudParams.x > 0 || NearCloudParams.y > 0);
    // Nubis（2017）の角度別の配分。層を長く通る地平線側にサンプルを多く割く。
    if (stableSampling && !nearView)
        distantSteps = (int)(RenderSize.z * lerp(1, 0.65, smoothstep(0.15, 0.8, abs(ray.y))));
    float fineDistance = nearView ? max(0, min(end, NearCloudParams.w) - start) : 0;
    int fineSteps = (int)ceil(fineDistance / 40);
    float fineStepLength = fineDistance / max(fineSteps, 1);
    int steps = distantSteps + fineSteps;
    float emptyStep = nearView ? 175 : clamp(5 * (end - start) / RenderSize.z, 175, 850);

    // 雲と同じ高度では、地形深度が跳ぶと手前のサンプル位置まで変わり、地平線に帯が出る。
    // この視点では距離に応じて歩幅を広げ、地形や雲層の端で止まるまで同じ間隔で進む。
    float growthStart = max(max(start, NearCloudParams.w), 1);
    float minStepGrowth = nearView
        ? exp2(log2(MAX_CLOUD_DISTANCE / growthStart) / distantSteps) - 1 : 0;
    // 粗い描画グリッドでは区間の中点を使う。フレーム番号で採取点を動かすと雲の縁が明滅する。
    float jitter = 0.5;
    if (!stableSampling)
        jitter = CLASSIC_FAST ? lerp(0.25, 0.75, hash12(pixel >> 1))
                              : frac(hash12(pixel) + Wind.w * 0.61803398875);

    // T はカメラから現在位置まで残った光の割合。radiance は蓄積した散乱光。
    CloudAccumulation accumulated;
    accumulated.radiance = 0;
    accumulated.transmittance = 1;
    accumulated.distanceMoment = 0;
    accumulated.weightSum = 0;
    float mu = dot(ray, SunDirection.xyz);
    // A low sun casts long, colored shadows. Restore the original sampling
    // gradually as it sets, and keep the original near the sun in the image.
    // 低い太陽では従来から budget と surface が0。斜光の長い影と積分間隔を保つ。
    bool fastMarch = !DAWN_SEA && CloudShapeTuning.z > 0.5 && !CUMULUS_CLOUDS && !CLASSIC_FAST
                     && !nearView && FormationControls.x == 0 && Controls.y < 0.002;
    float budget = fastMarch ? smoothstep(0.14, 0.26, SunDirection.y)
                               * (1 - smoothstep(0.84, 0.965, mu)) : 0;
    // When the remaining transmission is small, front layers already supply
    // nearly all the radiance. Preserve the much stricter solar-disk cutoff.
    float transmittanceLimit = mu > 0.9996 ? 0.00005 : lerp(0.005, 0.020, budget);
    // 飛行で視錐台ボクセルが有効になる手前から渦の追加分を徐々に消す。
    // 視線と太陽のなす角は陰影にだけ使い、雲の形には使わない。
    float eyeHeight = altitude(CameraTime.xyz);
    float gap = max(CloudLayer.x - eyeHeight, eyeHeight - CloudLayer.x - CloudLayer.y);
    float surface = fastMarch ? smoothstep(0.14, 0.26, SunDirection.y) * smoothstep(1100, 1600, gap)
                                * max(cumulusAmount(), 0.36 * Atmosphere.y) * saturate(CloudShapeTuning.y) : 0;
    float2 phases = cloudPhases(mu);
    float3 skyAmbient = cloudSkyAmbient();
    float cachedTau = 0, cachedSkyVisibility = 1, cachedDensity = 0, cachedDistance = -1e9;
    // 照明を実際に求めた直近2点から、視線に沿う光学厚と天空可視率の変化率を得る。
    float2 lightingSlope = 0;
    float transverse = max(0.3, sqrt(saturate(1 - mu * mu)));
    bool haveLighting = false, cachedFromVolume = false;
    bool shareAcrossRays = CLASSIC_FAST && CloudOcclusionRegion.w > 0.5 && mu < 0.96;
    bool useIntegratedLight = !CLASSIC_FAST && LightDensityRegion.w > 0 && mu < 0.965;
    // Extra light-atlas lookup budget per primary ray (also used by repair rays).
    int solarProbeCount = 0;
    float cachedFalloff = 0;
    int refinement = 0;
    float cursor = start;

    [loop]
    for (int i = 0; i < steps && cursor < end; i++)
    {
        // 区間を同じ予算内で最後まで積分できる歩幅を下限にする。
        bool fineStep = i < fineSteps;
        float remainingDistance = end - cursor;
        float minStep = nearView ? cursor * minStepGrowth : remainingDistance / (steps - i);
        minStep = min(minStep, remainingDistance);
        float distanceScale = lerp(0.60, 1, saturate(cursor / 18000));
        // Keep the high-frequency integration on the exposed surface. Farther
        // behind it at most T of any additional layer can reach the eye.
#if CIRRUS_DAWN_CACHE
        // 手前で光を64%以上遮った後だけ、内部の再分割と照明の更新頻度を抑える。
        float screened = 1 - smoothstep(0.045, 0.36, accumulated.transmittance);
#else
        float screened = budget * (1 - smoothstep(0.09, 0.63, accumulated.transmittance));
#endif
        int maxRefinement = screened > 0.64 ? 2 : 3;
        refinement = min(refinement, maxRefinement);
        float baseStep = emptyStep * distanceScale * (1 + 0.7 * screened);
        // 遠景だけ歩幅を最大60%広げる。薄層の並びと雲縁の再分割は維持する。
        baseStep *= 1 + budget * smoothstep(7200, 21500, cursor) * 0.6;
        float ds = fineStep ? min(fineStepLength, remainingDistance)
                            : min(remainingDistance, max(minStep, baseStep * exp2(-refinement)));
        float t = cursor + (fineStep ? 0.5 : jitter) * ds;
        float3 p = CameraTime.xyz + ray * t;
        float height, backgroundHeight, mask;
        BackgroundCloudSample background;
        float coarse = coarseCloudStep(p, t, surface, height, backgroundHeight, background, mask);

        // Bauer (2019), slide 50. 粗い形状に当たった区間を同じ始点から最大3回二分する。
        [loop]
        while (!fineStep && coarse >= 0.001 && refinement < maxRefinement && ds > minStep * 1.15)
        {
            // 明確に雲塊を捉えたら中間の再試行だけを省く。始点は維持する。
#if CIRRUS_DAWN_CACHE
            int levels = coarse > 0.3 ? maxRefinement - refinement : 1;
#else
            int levels = budget > 0.6 && coarse > 0.3 ? maxRefinement - refinement : 1;
#endif
            refinement += levels;
            ds = max(minStep, ds * exp2(-levels));
            t = cursor + jitter * ds;
            p = CameraTime.xyz + ray * t;
            coarse = coarseCloudStep(p, t, surface, height, backgroundHeight, background, mask);
        }
        float segmentStart = cursor;
        cursor = fineStep && i + 1 == fineSteps ? start + fineDistance : cursor + ds;
        // 薄層を中点の距離順で挿入する。空の区間を飛ばす場合も薄層だけは積分する。
        if (nextLayer < layers.count)
            accumulateTextureClouds(layers, nextLayer, t, ray, rayDx, rayDy, skyAmbient,
                                    transmittanceLimit, accumulated);
        if (accumulated.transmittance < transmittanceLimit)
            break;
        if (coarse < 0.001)
        {
            refinement = max(0, refinement - 1);
            haveLighting = false;
            continue;
        }
        // 縁の侵食には視線の歩幅と画素の投影幅を使い、離れた雲の細かなノイズを先に平均化する。
        // A pixel at the horizon can span many Worley texels even at Ultra. Keep the
        // stronger Low/Medium integration filter, and band-limit distant detail at
        // High/Ultra too. At fly-through distances the original lobes stay resolved.
        float footprint = max(ds * (stableSampling ? 0.5 : 0.22), t * 1.1 / RenderSize.y)
                          * smoothstep(1100, 2300, t);
        float backgroundDensity = detailBackgroundCloud(background, footprint) * CloudLayer.w;
        float2 cloudSample = compositeFormationDensity(p, height, backgroundHeight, true,
                                                       backgroundDensity);
        cloudSample.x *= mask;
        float density = cloudSample.x;
        if (density < 0.001)
        {
            haveLighting = false;
            continue;
        }
        // 光源方向に進む区間は同じ光路を再訪する。光路と直交する移動量を制限し、
        // 暗く滑らかな内部だけ少し長く再利用する。新しい密度は全ステップで評価する。
        float pixelRadius = clamp(t * 2.4 / RenderSize.y, 20, 160);
        float reuseDistance = min(180, pixelRadius / transverse);
        bool fastLighting = budget > 0.6 && t >= 1500;
        if (t >= 1500)
            reuseDistance *= 1 + 0.45 * budget + 1.35 * screened;
        if (cachedTau > 5 && cachedSkyVisibility < 0.4 && density > 0.25)
            reuseDistance *= 1.3;
        // 距離と密度の近い点では遮蔽を再利用する。Cumulusは奇数ステップでのみ再利用する。
        // 視線側の密度・透過率は区間ごとに求め、空の区間で照明のキャッシュを無効にする。
        bool allowSharedOcclusion = shareAcrossRays && t >= 1500 && density >= 0.12
                                    && backgroundHeight > 0.06 && backgroundHeight < 0.94;
        allowSharedOcclusion = allowSharedOcclusion || (useIntegratedLight && t > 350);
        float densityTolerance =
            cachedFromVolume ? max(0.025, density * 0.12) : max(0.04, density * 0.2);
        densityTolerance *= 1 + 0.9 * screened;
        bool reuseLighting = (DAWN_SEA || CloudPerformance.z > 0.5 || fastLighting) && haveLighting
                             && (!CUMULUS_CLOUDS || (i & 1) != 0)
                             && (!cachedFromVolume || allowSharedOcclusion)
                             && t - cachedDistance < reuseDistance
                             && abs(density - cachedDensity) < densityTolerance;
        [branch]
        if (!reuseLighting)
        {
            float2 previousLighting = float2(cachedTau, cachedSkyVisibility);
            bool previousFromVolume = cachedFromVolume;
            float2 visibility = 0;
            cachedFromVolume = false;
            cachedFalloff = 0;
            [branch]
            if (allowSharedOcclusion)
            {
                if (CLASSIC_FAST)
                    cachedFromVolume = sharedCloudOcclusion(p, backgroundHeight, density, visibility);
                else
                {
                    float probeWeight = solarProbeCount < 3 ? crownLightWeight(backgroundHeight) : 0;
                    probeWeight *= smoothstep(0.04, 0.30, accumulated.transmittance)
                                   * (1 - smoothstep(50, 120, footprint));
                    bool usedProbe;
                    cachedFromVolume = sharedIntegratedLight(p, backgroundHeight, density, fastLighting, probeWeight,
                                                             visibility, cachedFalloff, usedProbe);
                    if (usedProbe)
                        ++solarProbeCount;
                }
            }
            [branch]
            if (cachedFromVolume)
            {
                cachedTau = visibility.x;
                cachedSkyVisibility = visibility.y;
            }
            else
            {
#if CIRRUS_DAWN_SEA
                // 共有できたのは太陽光だけ。天空光を格子から取った扱いにはしない。
                // 主描画と履歴修復の両方がこの経路を使う。
                [branch]
                if (!dawnSolarDepth(IntegratedLight, p, backgroundHeight, density, mu, t,
                                    accumulated.transmittance, cachedTau))
#endif
                    cachedTau = lightOpticalDepth(p, density, cachedFalloff, fastLighting);
                if (!CUMULUS_CLOUDS)
                    cachedSkyVisibility = classicSkyVisibility(p, density);
            }
            if (DAWN_SEA || CloudPerformance.z > 0.5 || fastLighting)
            {
                // 太陽に沿う方向微分 d(tau)/ds = -sigma_t を初期勾配に使う。次の
                // 実測点からは横ずれや天空光も含む割線勾配へ切り替える。空隙・光源
                // キャッシュの切り替え・大きな跳躍をまたいだ差分には外挿を掛けない。
                float spacing = t - cachedDistance;
                bool sameRun = haveLighting && cachedFromVolume == previousFromVolume && spacing <= 220;
                lightingSlope = sameRun
                    ? (float2(cachedTau, cachedSkyVisibility) - previousLighting) / max(spacing, 1)
                    : float2(-mu * density * cloudExtinction(), 0);
            }
            cachedDensity = density;
            cachedDistance = t;
            haveLighting = true;
        }
        float extinction = density * cloudExtinction();
        float2 lightingEstimate = float2(cachedTau, cachedSkyVisibility);
        if (reuseLighting)
        {
            float2 bound = float2(1.25, 0.15);
            lightingEstimate += clamp(lightingSlope * (t - cachedDistance), -bound, bound);
        }
        float sunTau = max(lightingEstimate.x, 0);
        float sky = saturate(lightingEstimate.y);
        float2 response = 1;
        // 雲海の細かい明暗は光が直接届く肩だけに残す。谷の陰影は光学厚に任せる。
        float lobe = smoothstep(0.40, 0.64, backgroundHeight);
        float surfaceLight = budget * surface * smoothstep(0.09, 0.35, backgroundHeight)
                             * (1 - background.body.quiet)
                             * lerp(1, (0.52 + 0.48 * lobe) * saturate(1 - 0.55 * sunTau), Atmosphere.y)
                             * (1 - smoothstep(2, 8, lightingEstimate.x))
                             * (1 - smoothstep(24, 54, footprint));
        [branch]
        if (surfaceLight > 0.008)
        {
            float facing = localLightSlope(background, footprint);
            // 房の明るい面には太陽光が回り込む。遮られた部分にも天空光を残す。
            float exposed = exp(-1.35 * sunTau) * lerp(0.40, 1, sky);
            float sunGain = lerp(0.48, 2.45, exposed) * (1 + 0.88 * facing);
            float skyGain = lerp(0.72, 1.38, exposed) * (1 + 0.48 * facing);
            response = lerp(1, float2(sunGain, skyGain), surfaceLight);
        }
        float3 lighting = shadeCloud(p, cloudSample, sunTau, sky, phases, skyAmbient,
                                     cachedFalloff, response);

        // 消散と散乱の重みを、距離のモーメントにも使う。
        // For uniform extinction in a segment, the expected scatter depth measured
        // from its front is ds*(1/tau - T/(1-T)). The stochastic density probe may
        // be anywhere in the segment; feeding that jitter to reprojection moves a
        // stationary edge. Expand around tau=0 to avoid cancellation in the quotient.
        float tau = extinction * ds;
        float attenuation = exp(-tau);
        float center = tau < 0.25 ? 0.5 - tau * (1.0 / 12.0 - tau * tau / 720.0)
                                  : rcp(max(tau, 0.25)) - attenuation / max(1 - attenuation, 0.0001);
        accumulateCloudSample(accumulated, segmentStart + ds * center, lighting, attenuation);
        if (accumulated.transmittance < transmittanceLimit)
            break;
    }
    if (nextLayer < layers.count)
        accumulateTextureClouds(layers, nextLayer, MAX_CLOUD_DISTANCE, ray, rayDx, rayDy,
                                skyAmbient, transmittanceLimit, accumulated);

    // RGB は視点までの透過減衰を織り込んだ散乱光、A は背後の光に掛ける残存透過率 T。
    // 体積雲と薄層に同じ距離モーメントを用い、空気遠近の合成と再投影に渡す。
    result.color = float4(accumulated.radiance, accumulated.transmittance);
    float representative = accumulated.weightSum > 0.0001
        ? accumulated.distanceMoment / accumulated.weightSum : Atmosphere.z;
    result.metadata = float2(representative, scene);
    return result;
}

bool fourPhaseClouds()
{
    return Checkerboard.x > 1.5;
}

int2 checkerboardOffset()
{
    int phase = (int)Checkerboard.y;
    return int2(phase & 1, phase >> 1);
}

[numthreads(8, 8, 1)]
void CloudCS(uint3 id : SV_DispatchThreadID)
{
    uint2 size = (uint2)(Checkerboard.x > 0.5 ? Checkerboard.zw : RenderSize.xy);
    if (any(id.xy >= size))
        return;
    uint2 pixel = id.xy;
    if (fourPhaseClouds())
        pixel = id.xy * 2 + (uint2)checkerboardOffset();
    else if (Checkerboard.x > 0.5)
        pixel.x = id.x * 2 + ((id.y + (uint)Checkerboard.y) & 1);
    // 奇数の幅や高さで最後にできる未使用セルも初期化する。
    if (any(pixel >= (uint2)RenderSize.xy))
    {
        CloudOutput[id.xy] = float4(0, 0, 0, 1);
        MetadataOutput[id.xy] = Atmosphere.zz;
        return;
    }
    CloudRayResult result = traceCloudRay(pixel);
    CloudOutput[id.xy] = result.color;
    MetadataOutput[id.xy] = result.metadata;
}

bool tracedPixel(int2 pixel)
{
    if (fourPhaseClouds())
        return all((pixel & 1) == checkerboardOffset());
    return Checkerboard.x < 0.5 || ((pixel.x + pixel.y) & 1) == (int)Checkerboard.y;
}

int2 rawPixel(int2 pixel)
{
    if (fourPhaseClouds())
        return pixel >> 1;
    return int2(Checkerboard.x > 0.5 ? pixel.x >> 1 : pixel.x, pixel.y);
}

[numthreads(8, 8, 1)]
void TemporalCS(uint3 id : SV_DispatchThreadID)
{
    if (any(id.xy >= (uint2)RenderSize.xy))
        return;
    int2 pixel = id.xy;
    float2 uv = (id.xy + 0.5) / RenderSize.xy;
    bool fourPhase = fourPhaseClouds();
    bool traced = tracedPixel(pixel);
    bool nearSun = false;
    float scene = sceneDistance(uv);
    float4 current = float4(0, 0, 0, 1);
    float2 meta = float2(Atmosphere.z, scene);
    if (!traced)
    {
        float3 ray = worldRay(uv);
        float2 interval = cloudSegment(ray, scene);
        nearSun = fourPhase && dot(ray, SunDirection.xyz) > 0.995;
        if (Controls.w < 0.5 || (interval.y <= interval.x
            && (DAWN_SEA || !hasTextureCloudInterval(CameraTime.xyz, ray, nearCloudRayEnd(ray),
                                                     min(scene, MAX_CLOUD_DISTANCE)))))
        {
            CloudOutput[pixel] = current;
            MetadataOutput[pixel] = meta;
            ReconstructionOutput[pixel] = 3; // 地形遮蔽などで雲がないと解析的に確定。
            return;
        }
    }
    if (traced)
    {
        current = CloudTexture.Load(int3(rawPixel(pixel), 0));
        meta = CloudMetadata.Load(int3(rawPixel(pixel), 0));
        // TAAが有効なとき、新しく積分した画素は後段で一度だけ時間合成する。
        if (CloudSampling.w > 0.5)
        {
            CloudOutput[pixel] = current;
            MetadataOutput[pixel] = meta;
            ReconstructionOutput[pixel] = 0;
            return;
        }
    }

    float4 minimum = traced ? current : 1e10;
    float4 maximum = traced ? current : -1e10;
    bool haveBounds = traced;
    float4 neighbors = 0;
    float neighborWeight = 0, distanceMoment = 0, opacityWeight = 0;
    // 4相では未計算画素を囲む4点から距離を推定する。
    // 今回描いた画素は上下左右のサンプルを使い、履歴を片側の色だけで制限しない。
    int2 first = pixel - 1;
    if (fourPhase)
        first = traced ? pixel - 2 : pixel - ((pixel - checkerboardOffset()) & 1);
    int stride = fourPhase ? 2 : 1;
    [unroll]
    for (int y = 0; y < 3; ++y)
        [unroll]
        for (int x = 0; x < 3; ++x)
        {
            int offset = abs(x - 1) + abs(y - 1);
            if (fourPhase && (traced ? offset > 1 : (x == 2 || y == 2)))
                continue;
            int2 q = first + int2(x, y) * stride;
            if (any(q < 0) || any(q >= (int2)RenderSize.xy) || !tracedPixel(q))
                continue;
            float4 v = CloudTexture.Load(int3(rawPixel(q), 0));
            float2 m = CloudMetadata.Load(int3(rawPixel(q), 0));
            float w = Checkerboard.x > 0.5
                      ? exp(-abs(m.y - scene) / max(80, scene * 0.02)) : 1;
            if (w > 0.001)
            {
                haveBounds = true;
                minimum = min(minimum, v);
                maximum = max(maximum, v);
            }
            if (!traced && (fourPhase || offset == 1))
            {
                if (fourPhase)
                {
                    float2 spatial = saturate(1 - abs(float2(q - pixel)) * 0.5);
                    w *= spatial.x * spatial.y;
                }
                neighbors += v * w;
                neighborWeight += w;
                float opacity = (1 - v.a) * w;
                distanceMoment += m.x * opacity;
                opacityWeight += opacity;
            }
        }
    if (!traced && neighborWeight > 0.001)
    {
        current = neighbors / neighborWeight;
        meta.x = opacityWeight > 0.0001 ? distanceMoment / opacityWeight : Atmosphere.z;
    }
    // 高コントラストの縁は、再投影位置と今回直接積分した近傍を追加で照合する。
    const float3 luminance = float3(0.2126, 0.7152, 0.0722);
    bool detailEdge = false;
    if (fourPhase && !traced && haveBounds)
    {
        float contrast = dot(maximum.rgb - minimum.rgb, luminance);
        detailEdge = maximum.a - minimum.a > 0.18
                     || (minimum.a < 0.92 && maximum.a > 0.99)
                     || contrast > 0.05 + 0.3 * dot(maximum.rgb, luminance);
    }
    if (!traced && (!haveBounds || neighborWeight <= 0.001 || nearSun))
    {
        CloudOutput[pixel] = current;
        MetadataOutput[pixel] = meta;
        ReconstructionOutput[pixel] = 2;
        return;
    }

    // 雲の代表位置を前フレームへ戻す。風の移動分も引いて同じ雲塊を対応させる。
    float3 world = previousCloudPosition(CameraTime.xyz + worldRay(uv) * meta.x);
    float4 previousClip = mul(float4(world, 1), PreviousViewProjection);
    float2 previousUV = previousClip.xy / max(previousClip.w, 0.001) * float2(0.5, -0.5) + 0.5;
    float valid = PreviousWind.w;
    if (previousClip.w <= 0 || any(previousUV < 0.002) || any(previousUV > 0.998))
        valid = 0;
    // 画面外と履歴無効の未計算画素は、前フレームの深度・色を読む前に修復へ送る。
    if (DAWN_SEA && !traced && valid == 0)
    {
        CloudOutput[pixel] = current;
        MetadataOutput[pixel] = meta;
        ReconstructionOutput[pixel] = 2;
        return;
    }
    int2 historyPixel = clamp(int2(previousUV * RenderSize.xy), 0, int2(RenderSize.xy) - 1);
    // 縁では深度・色・年齢を同じ1画素から読む。透明な空と厚い雲を補間しない。
    float2 oldMeta = detailEdge ? HistoryMetadata.Load(int3(historyPixel, 0))
                                : HistoryMetadata.SampleLevel(LinearClamp, previousUV, 0);
    float expected = length(world - PreviousCamera.xyz);
    float2 motion = abs(previousUV - uv) * RenderSize.xy;
    if (detailEdge && (max(motion.x, motion.y) > 1.0
        || abs(oldMeta.x - expected) > max(160, 0.045 * expected)))
        valid = 0;

    // 距離が合わない履歴や、前フレームでは地形の裏にあった履歴は捨てる。
    if (abs(oldMeta.x - expected) > max(900, expected * 0.1))
        valid = 0;
    if (oldMeta.y < expected - 200 && oldMeta.y < Atmosphere.z * 0.99)
        valid = 0;
    if (!traced)
    {
        if (neighborWeight <= 0.001)
            valid = 0;
        // 前回の距離を今の視線へ戻し、斜面や雲の端で誤った履歴を継がない。
        float3 oldPosition = PreviousCamera.xyz
                             + normalize(world - PreviousCamera.xyz) * oldMeta.x;
        oldPosition = currentCloudPosition(oldPosition);
        float4 clip = mul(float4(oldPosition, 1), ViewProjection);
        float2 projectedUV = clip.xy / max(clip.w, 0.001) * float2(0.5, -0.5) + 0.5;
        if (clip.w <= 0 || any(abs(projectedUV - uv) * RenderSize.xy > (detailEdge ? 0.65 : 1.5)))
            valid = 0;
        float distance = dot(oldPosition - CameraTime.xyz, worldRay(uv));
        if (distance <= 0 || (distance > scene + 100 && oldMeta.x < Atmosphere.z * 0.99))
            valid = 0;
        if (valid > 0.5)
        {
            meta.x = min(distance, Atmosphere.z);
        }
    }

    float4 old = detailEdge ? HistoryTexture.Load(int3(historyPixel, 0))
                            : HistoryTexture.SampleLevel(LinearClamp, previousUV, 0);
    float4 clampedHistory = clamp(old, minimum, maximum);
    float historyWeight = Checkerboard.x > 0.5 ? min(PreviousWind.z, 0.8) : PreviousWind.z;
    uint age = 0;
    if (fourPhase && valid > 0.5)
    {
        uint prior = PreviousReconstruction.Load(int3(historyPixel, 0));
        age = (prior >> 2) + 1;
        if (traced)
        {
            // 前回の更新から空いた時間に合わせ、古い明るさの残り方を調整する。
            historyWeight = pow(abs(historyWeight), (float)min(age, 4u));
        }
        else
        {
            // 位相ごとの色の範囲は履歴の採否に使う。有効な色を毎フレーム切り詰めると明滅する。
            float brightnessError = abs(dot(old.rgb - clampedHistory.rgb, luminance));
            float brightnessTolerance = 0.04 + 0.15 * dot(clampedHistory.rgb, luminance);
            if (age > 3 || abs(old.a - clampedHistory.a) > 0.06
                || brightnessError > brightnessTolerance)
                valid = 0;
            [branch]
            if (detailEdge && valid > 0.5)
            {
                // RGBの最小最大の箱に入るだけでは不十分。今フレームの少なくとも
                // 1本のレイがこの色・透過率を支持し、前回も解析的な地形遮蔽でないこと。
                bool supported = false;
                [unroll]
                for (int y = 0; y < 2; ++y)
                    [unroll]
                    for (int x = 0; x < 2; ++x)
                    {
                        int2 q = first + int2(x, y) * 2;
                        if (any(q < 0) || any(q >= (int2)RenderSize.xy))
                            continue;
                        int2 packed = rawPixel(q);
                        float4 sampleColor = CloudTexture.Load(int3(packed, 0));
                        float sceneDepth = CloudMetadata.Load(int3(packed, 0)).y;
                        float3 error = abs(sampleColor.rgb - old.rgb);
                        supported = supported || (abs(sampleColor.a - old.a) < 0.10
                            && all(error < 0.045 + 0.18 * max(old.rgb, sampleColor.rgb))
                            && abs(sceneDepth - scene) < max(100, scene * 0.04));
                    }
                if (!supported || (prior & 3u) == 3u)
                    valid = 0;
            }
        }
    }
    // 下位2bitは計算・履歴・修復・透明。履歴を採用したときは上位に経過フレーム数。
    ReconstructionOutput[pixel] = traced ? 0u : (valid > 0.5 ? (1u | (age << 2)) : 2u);
    float weight = valid * (traced ? historyWeight : 1);
    float4 history = clampedHistory;
    if (!traced)
    {
        if (fourPhase)
            history = old;
        else if (CloudSampling.y > 0.5)
        {
            // 低解像度の2相では、妥当な履歴が位相ごとの細かな範囲差で明滅しないようにする。
            float4 tolerance = float4(0.015 + maximum.rgb * 0.08, 0.035);
            history = clamp(old, minimum - tolerance, maximum + tolerance);
        }
    }
    CloudOutput[id.xy] = lerp(current, history, weight);
    MetadataOutput[id.xy] = meta;
}

// 履歴がない露出部分は空間補間で済ませず、そのフレームでレイマーチする。
// UAVと同じテクスチャをSRVに束縛せず、独立したR32_UINTマスクだけを読む。
// A disoccluded edge often needs just one or two rays per hardware wave. Gather a
// 32x16 tile into shared memory, then give adjacent lanes the occupied pixels. The
// density samples and subpixel seeds are functions of the original pixel coordinates.
groupshared uint repairCount;
groupshared uint repairPixels[32 * 16];

Texture2D<uint> RepairWork : register(t51);
Texture2D<uint> RepairWorkCount : register(t52);

[numthreads(64, 1, 1)]
void PackedRepairCS(uint3 group : SV_GroupID, uint lane : SV_GroupIndex)
{
    uint index = (group.x + 1024u * group.y) * 64u + lane;
    if (index >= RepairWorkCount.Load(int3(0, 0, 0)))
        return;
    uint width = (uint)RenderSize.x;
    uint packed = RepairWork.Load(int3(index % width, index / width, 0));
    uint2 pixel = uint2(packed & 65535u, packed >> 16);
    CloudRayResult result = traceCloudRay(pixel);
    CloudOutput[pixel] = result.color;
    MetadataOutput[pixel] = result.metadata;
}

[numthreads(32, 2, 1)]
void RepairCS(uint3 group : SV_GroupID, uint lane : SV_GroupIndex)
{
    uint2 size = (uint2)RenderSize.xy;
    uint2 tile = group.xy * uint2(32, 16);
    // Keep hot reload compatible with the existing dispatch grid and older shader dirs.
    // The test is uniform across each group, before either group barrier.
    if (any(tile >= size))
        return;
    if (lane == 0)
        repairCount = 0;
    GroupMemoryBarrierWithGroupSync();

    // Each wave reads one contiguous row at a time. The counter can never exceed
    // 512, including odd-sized textures and a tile in which all pixels need repair.
    [unroll]
    for (uint i = 0; i < 8; ++i)
    {
        uint local = lane + i * 64;
        uint2 pixel = tile + uint2(local & 31, local >> 5);
        if (all(pixel < size) && (CloudReconstruction.Load(int3(pixel, 0)) & 3u) == 2u)
        {
            uint slot;
            InterlockedAdd(repairCount, 1u, slot);
            repairPixels[slot] = local;
        }
    }
    GroupMemoryBarrierWithGroupSync();

    [loop]
    for (uint slot = lane; slot < repairCount; slot += 64)
    {
        uint local = repairPixels[slot];
        uint2 pixel = tile + uint2(local & 31, local >> 5);
        CloudRayResult result = traceCloudRay(pixel);
        CloudOutput[pixel] = result.color;
        MetadataOutput[pixel] = result.metadata;
    }
}
