#include "common.hlsli"

// Filtered density for broad secondary-ray intervals. The primary shape and its silhouettes
// always use the procedural density. R stores eroded density and G the coarse envelope.
RWTexture3D<float2> LightDensityOutput : register(u0);

[numthreads(4, 4, 4)]
void LightDensityCS(uint3 id : SV_DispatchThreadID)
{
    uint3 size;
    LightDensityOutput.GetDimensions(size.x, size.y, size.z);
    if (any(id >= size))
        return;

    bool horizon;
    float h = lightGridHeight(id.y, DENSITY_SLICES, horizon);
    float scale = horizon ? HorizonLightScale : 1;
    float2 xz = lightGridCenter(horizon) + Wind.xy
                + ((id.xz + 0.5) / float2(size.xz) - 0.5) / (LightDensityRegion.z * scale);
    float height = CloudLayer.x + h * CloudLayer.y;
    // Match the actual atmospheric shell, including the camera-centred exploration chart.
    float2 radial = xz - planetCenter().xz;
    float radialSq = dot(radial, radial);
    float radius = PLANET_RADIUS + height;
    float y = height - radialSq / (radius + sqrt(max(radius * radius - radialSq, 0)));
    float footprint = 0.45 * LightDensityRegion.w / scale;
    BackgroundCloudSample cloud = sampleBackgroundCloud(float3(xz.x, y, xz.y), h, false, footprint);
    float fine = detailBackgroundCloud(cloud, footprint);
    LightDensityOutput[id] = float2(fine, cloud.density) * CloudLayer.w;
}
