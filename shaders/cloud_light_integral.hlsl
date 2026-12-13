#include "common.hlsli"

Texture3D<float2> DensitySource : register(t50);
RWTexture3D<float4> IntegratedLightOutput : register(u0);

float2 densityAt(float2 uv, float h, bool horizon)
{
    // The first and last nodes of the density atlas sit on the two shell boundaries.
    float y = lightGridSlice(h, horizon, DENSITY_SLICES);
    return DensitySource.SampleLevel(LinearClamp, float3(uv.x, y, uv.y), 0);
}

[numthreads(4, 4, 4)]
void IntegratedLightCS(uint3 id : SV_DispatchThreadID)
{
    uint3 size;
    IntegratedLightOutput.GetDimensions(size.x, size.y, size.z);
    if (any(id >= size))
        return;
    float2 uv = (id.xz + 0.5) / float2(size.xz);
    bool horizon;
    float h = lightGridHeight(id.y, LIGHT_SLICES, horizon);
    float invSpan = LightDensityRegion.z * (horizon ? HorizonLightScale : 1);
    float height = CloudLayer.x + h * CloudLayer.y;
    float2 xz = lightGridCenter(horizon) + Wind.xy + (uv - 0.5) / invSpan;
    float2 radial = xz - planetCenter().xz;
    float r = PLANET_RADIUS + height;
    float y = height - dot(radial, radial) / (r + sqrt(max(0, r * r - dot(radial, radial))));
    float3 p = float3(xz.x, y, xz.y);
    float reach = integratedLightReach(p, height);
    float2 densities = densityAt(uv, h, horizon);
    float up = min(900, (1 - h) * CloudLayer.y);
    float skyDensity = densities.x / 9
        + 0.512485826 * densityAt(uv, h + 0.355051026 * up / CloudLayer.y, horizon).y
        + 0.376403063 * densityAt(uv, h + 0.844948974 * up / CloudLayer.y, horizon).y;
    // 密度格子は風と動く。固定マスクは照明の積分時に掛け、密度の再生成を避ける。
    // 鉛直方向の3点は同じXZを通るので1回の参照でよい。
    float mask = cloudMaskAt(xz);
    float tauSky = skyDensity * up * cloudExtinction() * 0.6 * mask;

    // Fixed-density texture lookups only. Never clamp light that leaves the atlas to
    // its last column. Mark such a result unusable unless its light is already extinguished.
    int count = clamp((int)ceil(reach / 125), 1, 44);
    float ds = reach / count;
    float tau = 0;
    float momentBias = 0;
    [loop]
    for (int i = 0; i < count && tau < 17; ++i)
    {
        float d = (i + 0.5) * ds;
        float2 lightUv = uv + SunDirection.xz * (d * invSpan);
        float guard = 0.5 * LightDensityRegion.w * LightDensityRegion.z;
        if (any(lightUv < guard) || any(lightUv > 1 - guard))
        {
            momentBias = 30000;
            break;
        }
        float lightH = (altitude(p + SunDirection.xyz * d) - CloudLayer.x) / CloudLayer.y;
        if (lightH > 1)
            break;
        float2 lightDensity = densityAt(lightUv, lightH, horizon);
        float density = CUMULUS_CLOUDS ? lightDensity.x
                         : lerp(lightDensity.x, lightDensity.y, smoothstep(890, 1165, d));
        tau += density * ds * cloudExtinction() * cloudMaskAt(xz + SunDirection.xz * d);
    }
    float bounded = min(tau, 20);
    IntegratedLightOutput[id] = float4(bounded, tauSky, densities.x * mask, bounded * bounded + momentBias);
}
