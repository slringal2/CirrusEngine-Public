// 朝焼けの直射光専用。既存の照明格子で光学厚を共有できない点を補う。
// 視線上の密度や天空光はこの格子を通さない。RG は侵食後と侵食前の密度。
// どちらも CloudLayer.w を掛ける前に保存するので、濃度が 1 を超えてもよい。
Texture3D<float2> DawnDensity : register(t54);
Texture3D<float2> DistantDensity : register(t55);
RWTexture3D<float2> DawnDensityOutput : register(u0);

cbuffer DawnUpdate : register(b1)
{
    float2 PreviousCenter;
    uint ScrollOnly;
    uint GridWidth;
};

// 局所 48 層と中距離 32 層を Y 軸に連結する。幅 384 の場合、中心の移動単位
// 2,560 m はそれぞれ 64 / 24 セル。ワールドに対して同じセルを同じ位置に書く。
static const float2 DAWN_SPANS = float2(15360, 40960);
static const uint DAWN_LOCAL = 48;
static const uint DAWN_MIDDLE = 32;
static const uint DAWN_HEIGHT = DAWN_LOCAL + DAWN_MIDDLE;

[numthreads(4, 4, 4)]
void DawnDensityCS(uint3 id : SV_DispatchThreadID)
{
    bool middle = id.y >= DAWN_LOCAL;
    float span = middle ? DAWN_SPANS.y : DAWN_SPANS.x;
    float2 center = LightDensityRegion.xy;
    float cell = span / GridWidth;
    float2 material = center + (float2(id.xz) + 0.5 - GridWidth * 0.5) * cell;

    // カメラの移動だけなら前回と重なる領域を残す。風・密度の変化時は全更新。
    if (ScrollOnly && all(abs(material - PreviousCenter) < span * 0.5))
        return;

    float h = middle ? (float(id.y) - DAWN_LOCAL) / (DAWN_MIDDLE - 1)
                     : float(id.y) / (DAWN_LOCAL - 1);
    float2 xz = material + Wind.xy;
    float2 radial = xz - planetCenter().xz;
    float horizontalSq = dot(radial, radial);
    float height = CloudLayer.x + CloudLayer.y * h;
    float r = PLANET_RADIUS + height;
    float y = height - horizontalSq / (r + sqrt(max(0, r * r - horizontalSq)));
    BackgroundCloudSample cloud = sampleBackgroundCloud(float3(xz.x, y, xz.y), h, false, 0);

    // 負の座標でも余りを [0, width) に正規化する。読み出しは LinearWrap。
    uint2 shift = uint2(round(frac(center / span) * GridWidth));
    uint2 dest = (id.xz + shift) % GridWidth;
    DawnDensityOutput[uint3(dest.x, id.y, dest.y)] =
        float2(detailBackgroundCloud(cloud, 0), cloud.density);
}

float cachedDawnDensity(float2 material, float h, bool detail, bool middle)
{
    float2 uv = material / (middle ? DAWN_SPANS.y : DAWN_SPANS.x) + 0.5;
    float slice = middle ? DAWN_LOCAL + (DAWN_MIDDLE - 1) * h : (DAWN_LOCAL - 1) * h;
    float y = (slice + 0.5) / DAWN_HEIGHT;
    float2 density = DawnDensity.SampleLevel(LinearWrap, float3(uv.x, y, uv.y), 0);
    // 補間で空隙に広がった薄い密度が長い斜光を遮り過ぎるのを抑える。
    float bias = middle ? 0.026 : 0.008;
    return max(0, detail ? density.x - bias : density.y - 0.5 * bias) * CloudLayer.w;
}

// 既存の遠景格子より外でも、雲頂と被覆率は同じ配置マップから取る。
// 数十 km 先の二次レイだけは、細かな侵食・変位を平均化して大きな遮蔽を残す。
float horizonDawnDensity(float3 p, float2 material, float h, bool detail)
{
    float4 placement = cloudPlacement(material);
    float depth = max(placement.a - placement.b, 0.01);
    float localHeight = (h - placement.b) / depth;
    float growth = cloudDeckGrowth(placement.a);
    float top = 1 - smoothstep(0.74 - 0.17 * growth, 1, localHeight + 0.034);
    float bottom = smoothstep(0, 0.055, h - placement.b);
    float3 shape = float3(material.x, p.y, material.y);
    shape.xz += float2(h * h * 480, -h * 220) * 0.22;
    shape.xz *= CloudShapeTuning.x;
    shape.y *= lerp(1.5, 0.9, saturate((placement.a - 0.46) / 0.52));
    float base = BaseNoise.SampleLevel(LinearWrap, shape * 0.000115 + float3(0.13, 0.27, 0.38), 0).r;
    float sheet = smoothstep(0.74, 0.96, placement.r);
    float support = max(0.57 * (1 - growth) * sheet, cloudDeckFloor(localHeight, placement.r));
    float density = saturate(remap01(max(support, base) * top * bottom, 1 - placement.r, 1) * 2.1);
    float cut = 0.26 * (1 - density * 0.55) * CloudShapeTuning.y;
    return (detail ? remap01(density, cut, 1) : density) * CloudLayer.w;
}

float dawnRayDensity(float3 p, bool detail)
{
    float h = (altitude(p) - CloudLayer.x) / CloudLayer.y;
    if (h <= 0 || h >= 1)
        return 0;
    float2 material = p.xz - Wind.xy;
    float2 offset = abs(p.xz - CameraTime.xz);
    float edge = max(offset.x, offset.y);

    // 境界はカメラから測り、中心のスナップ時にも同じ位置で滑らかに混ぜる。
    // 最大ずれ 1,280 m と半セルを引いても参照が範囲外に出ない距離を使う。
    [branch]
    if (edge < 5650)
        return cachedDawnDensity(material, h, detail, false);
    float result = 0;
    [branch]
    if (edge < 19000)
    {
        result = cachedDawnDensity(material, h, detail, true);
        if (edge < 6350)
            result = lerp(cachedDawnDensity(material, h, detail, false), result, smoothstep(5650, 6350, edge));
        if (edge < 17500)
            return result;
    }

    [branch]
    if (edge < 35400)
    {
        float2 uv = (material - DawnLightRegion.xy) * DawnLightRegion.z + 0.5;
        float y = lightGridSlice(h, true, DENSITY_SLICES);
        float2 d = DistantDensity.SampleLevel(LinearClamp, float3(uv.x, y, uv.y), 0);
        float distant = max(0, detail ? d.x - 0.07 * CloudLayer.w : d.y - 0.035 * CloudLayer.w);
        result = lerp(result, distant, smoothstep(17500, 19000, edge));
        if (edge < 33000)
            return result;
    }
    return lerp(result, horizonDawnDensity(p, material, h, detail), smoothstep(33000, 35400, edge));
}
