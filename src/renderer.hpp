#pragma once
#include "weather.hpp"
#include "cloud_formations.hpp"
#include "cloud_volume.hpp"
#include "ui.hpp"
#include "world.hpp"
#include <Windows.h>
#include <d3d11.h>
#include <dxgi.h>
#include <DirectXMath.h>
#include <wrl/client.h>
#include <array>
#include <filesystem>
#include <iosfwd>
#include <memory>
#include <optional>
#include <string>
#include <vector>

namespace cirrus
{
using Microsoft::WRL::ComPtr;
inline constexpr UINT cloudTypeTextureSlot = 45; // shaders/common.hlsli の t45～t47
inline constexpr std::size_t textureCloudLayerCount = 3;
inline constexpr UINT cloudRegionTypeSlot = cloudTypeTextureSlot + static_cast<UINT>(textureCloudLayerCount);
inline constexpr UINT cloudRegionCoverageSlot = cloudRegionTypeSlot + 1;
inline constexpr UINT lightDensitySlot = cloudRegionCoverageSlot + 1; // t50
inline constexpr UINT repairWorkSlot = lightDensitySlot + 1, repairCountSlot = repairWorkSlot + 1;
inline constexpr UINT cloudMaskSlot = repairCountSlot + 1; // t53
inline constexpr UINT dawnDensitySlot = cloudMaskSlot + 1; // t54
inline constexpr UINT distantDensitySlot = dawnDensitySlot + 1; // t55
inline constexpr UINT shaderResourceCount = distantDensitySlot + 1;
using ShaderResources = std::array<ID3D11ShaderResourceView *, shaderResourceCount>;
enum class Quality
{
    Low,
    Medium,
    High,
    Ultra
};

enum class CloudStyle
{
    Classic,
    Cumulus
};

// 既存の0～8を保ち、scene.hlsl の textureDebugView と同じ番号で共有する。
enum class DebugView
{
    Final,
    CloudTransmittance,
    CloudShadow,
    Normal,
    Albedo,
    FogScattering,
    Weather,
    PerlinWorley,
    DetailWorley,
    BaseWorley,
    SceneDepth,
    TerrainShadow,
    Sky,
    CloudRadiance,
    CloudDistance,
    AerialScattering,
    AerialTransmittance,
    FogTransmittance,
    AtmosphereLut,
    RawCloudRadiance,
    RawCloudTransmittance,
    Roughness,
    Rain,
    CloudReconstruction,
    TowerControl,
    CloudWarp,
    CloudMap,
    CloudHeightLut,
    CloudShadowDepth,
    Metallic,
    NearShadow,
    RiverSurface,
    Ssao,
    ScreenShadow,
    GrassShadow,
    CloudVeilMask,
    CirrusStreakMask,
    CloudScalesMask,
    CloudRegionType,
    CloudRegionCoverage,
    WorldCloudMask,
    Count
};

struct TextureCloudLayerSettings
{
    float altitude, amount;
};

struct TextureCloudType
{
    std::string id, label;
    std::filesystem::path image;
    TextureCloudLayerSettings defaults{};
    float halfThickness = 0, opticalDepth = 0, period = 0;
    bool profile = false;
    float texels = 1;
    ComPtr<ID3D11ShaderResourceView> texture;
};

struct TextureCloudRegionMap
{
    std::filesystem::path image;
    float period = 0;
    DirectX::XMUINT2 size{};
    ComPtr<ID3D11ShaderResourceView> texture;
};

struct Options
{
    int width = 1600, height = 900, frames = 48;
    WeatherKind weather = WeatherKind::PartlyCloudy;
    Quality quality = Quality::High;
    CloudStyle cloudStyle = CloudStyle::Classic;
    std::optional<float> cloudSeaBlend; // 起動時の手動値 [0, 1]。未設定時は滑らかな雲海。
    float elevation = 28, azimuth = -26, exposure = 1.0f;
    bool headless = false, warp = false, checkShaders = false, ui = true, shadows = true,
         clouds = true;
    bool automatic = false, vsync = true, debugLayer = false;
    bool weatherDemo = false, rain = true, lightning = true;
    bool fullCloudLighting = false, cloudFastMarch = true;
    bool lightDensityGrid = true;
    bool dawnLightCache = false;
    bool packedCloudRepair = true;
    bool ssao = true, screenShadows = true, grassShadows = true;
    bool cloudTaa = true, checkerboard = true, classicFast = false, nearCloudVoxels = true;
    bool textureCloudLayers = true;
    // 0: quality preset, 1: full, 2: half width/height, 4: quarter width/height.
    int cloudDivisor = 0;
    // Zero uses the quality preset for generated volumes or the native DDS size.
    UINT cloudBaseResolution = 0, cloudDetailResolution = 0;
    int checkerPhases = 0; // 0 selects the quality preset.
    std::string formationMode = "none";
    std::filesystem::path formationFile;
    float formationStrength = 1, formationScale = 1, formationSpeed = 1;
    double lightningAt = -1;
    std::filesystem::path recordDirectory;
    double fixedDt = 0;
    int transition = -1;
    double transitionSeconds = 18;
    double benchmarkSeconds = 0;
    std::filesystem::path benchmarkOutput = "captures/benchmark.json";
    int debugView = 0;
    bool textureViewer = false;
    float textureSlice = 0.41f;
    int textureAxis = 2;
    std::string camera;
    std::string cameraPath;
    std::filesystem::path capture, shaderDirectory, assetsDirectory, cloudTextureDirectory;
    std::filesystem::path cloudLayerFile;
    std::filesystem::path cloudMaskFile;
    DirectX::XMFLOAT4 cloudMaskArea{0, 0, 10000, 10000}; // centre X/Z, width, depth [m]
    std::string soloTextureCloud;
    bool openWorld = false, vegetation = true;
    float timeOfDay = -1, spawnX = -6.1f, spawnZ = -37;
    std::optional<DirectX::XMFLOAT2> startLook;
    double daySeconds = 0;
    std::filesystem::path modelPath;
    float modelScale = 1;
};

struct Camera
{
    DirectX::XMFLOAT3 position{0, 330, -1600};
    float yaw = 0, pitch = 0.11f;
};

// shaders/common.hlsli の cbuffer Frame と同じ順序・配置を保つCPU側の定数。
struct FrameData
{
    DirectX::XMFLOAT4X4 viewProjection, inverseViewProjection, previousViewProjection,
        lightViewProjection, nearLightViewProjection;
    DirectX::XMFLOAT4 cameraTime, previousCamera;
    DirectX::XMFLOAT4 sunDirection, solarExposure, resolution, cloudLayer, weather;
    DirectX::XMFLOAT4 wind, previousWind, shadowRegion, renderSize, controls, atmosphere;
    DirectX::XMFLOAT4 textureInspection;
    DirectX::XMFLOAT4 weatherEffects, lightningSource, lightningTarget;
    DirectX::XMFLOAT4 cloudPerformance;
    DirectX::XMFLOAT4 checkerboard;
    DirectX::XMFLOAT4 worldRendering;
    DirectX::XMFLOAT4 formationControls, formationLayer;
    std::array<CloudFormation, maxCloudFormations> formations;
    DirectX::XMFLOAT4 cloudOcclusionRegion, cameraForward, nearCloudParams, cloudSampling;
    DirectX::XMFLOAT4X4 grassLightViewProjection;
    DirectX::XMFLOAT4 groundLighting, sceneDepthProjection, cloudShapeTuning;
    std::array<DirectX::XMFLOAT4, textureCloudLayerCount> textureCloudLayers;
    std::array<DirectX::XMFLOAT4, textureCloudLayerCount> textureCloudMaps;
    DirectX::XMFLOAT4 textureCloudRegions;
    DirectX::XMFLOAT4 lightDensityRegion;
    DirectX::XMFLOAT4 cloudMaskArea, dawnLightRegion;
};

static_assert(sizeof(FrameData) % 16 == 0, "D3D11 constant buffer alignment");

struct Texture
{
    ComPtr<ID3D11Texture2D> texture;
    ComPtr<ID3D11ShaderResourceView> srv;
    ComPtr<ID3D11RenderTargetView> rtv;
    ComPtr<ID3D11UnorderedAccessView> uav;
};

struct VolumeTexture
{
    ComPtr<ID3D11ShaderResourceView> srv;
    ComPtr<ID3D11UnorderedAccessView> uav;
};

struct CloudRepairShader
{
    ComPtr<ID3D11ComputeShader> tileShader, packedShader;
    DirectX::XMUINT2 pixelsPerGroup{8, 8};
};

struct CloudShaderSet
{
    ComPtr<ID3D11ComputeShader> mapCS, nearCloudCS, shadowCS, marchCS, densityCS, integralCS;
    CloudRepairShader repair;
    bool supportsHorizonGrid = false, supportsDawnGrid = false;
};

struct ShaderSet
{
    ComPtr<ID3D11ComputeShader> buildRepairWorkCS, buildRepairArgsCS;
    ComPtr<ID3D11VertexShader> geometryVS, shadowVS, fullscreenVS, rainVS, meshVS, grassVS,
        grassShadowVS;
    ComPtr<ID3D11PixelShader> geometryPS, compositePS, rainPS, meshPS, meshShadowPS, resolveEdgesPS,
        grassPS;
    ComPtr<ID3D11ComputeShader> noiseCS, weatherCS, transmittanceCS, skyCS, skyAmbientCS,
        temporalCS, cloudAntialiasCS, aerialCS, grassPlacementCS, nearCloudIntegrateCS, screenLightingCS;
    ComPtr<ID3D11ComputeShader> fastClassicMarchCS, fastClassicTemporalCS, cloudOcclusionCS;
    CloudRepairShader fastClassicRepair;
    ComPtr<ID3D11ComputeShader> dawnSeaMarchCS, dawnSeaTemporalCS;
    CloudRepairShader dawnSeaRepair;
    ComPtr<ID3D11ComputeShader> dawnDensityCS, cachedDawnMarchCS;
    CloudRepairShader cachedDawnRepair;
    std::array<CloudShaderSet, 2> cloudStyles;
    bool generalFourPhase = false;
    ComPtr<ID3D11InputLayout> geometryLayout, meshLayout;
};

class Renderer
{
  public:
    Renderer(HWND window, const Options &options);
    ~Renderer();
    void resize(int width, int height);
    void frame(double dt, bool focused);
    void key(UINT key);
    void look(float dx, float dy);
    void pointer(int x, int y, bool down, bool pressed);
    void capture(const std::filesystem::path &file, bool includeDiagnostics = true);
    void recordWeather(std::ostream &output, uint64_t frame) const;
    void finishValidation();

    bool wantsCapture()
    {
        bool b = captureRequested_;
        captureRequested_ = false;
        return b;
    }

    const std::string &adapter() const
    {
        return adapter_;
    }

    bool shaderCheckOnly() const
    {
        return options_.checkShaders;
    }

  private:
    void createDevice(HWND window);
    ShaderSet compileShaders();
    void initializeResources();
    void updateCloudNoise();
    void makeTerrain();
    void makeShadowDepth(ComPtr<ID3D11DepthStencilView> &dsv,
                         ComPtr<ID3D11ShaderResourceView> &srv, UINT size = 2048);
    Texture makeTexture(int w, int h, DXGI_FORMAT format, bool target, bool unordered,
                        bool mipmaps = false);
    void makeTargets();
    void updateConstants();
    void updateNearClouds();
    VolumeTexture makeVolume(int width, int height, int depth, DXGI_FORMAT format);
    void updateCloudOcclusion(bool shareLighting, const DirectX::XMFLOAT4 &previousSun);
    void updateLightDensity(bool shareLighting);
    void buildDawnDensity();
    void bindVolumeParameters(const void *parameters);
    int checkerPhases(const ShaderSet &set) const;
    void makeCloudRawTargets(int phases);
    void prepareRepairWork();
    bool fastClassic() const;
    bool canUseDawnSea() const;
    void setGeometryProjection(const DirectX::XMFLOAT4X4 &projection);
    void drawGeometry(bool shadow, bool localPass = false);
    void drawGrassShadow();
    void moveCamera(float forward, float side, float vertical, double dt, bool fast);
    void drawRain();
    void compute(ID3D11ComputeShader *shader, int x, int y, int z,
                 const std::vector<ID3D11UnorderedAccessView *> &outputs, ShaderResources inputs,
                 ID3D11Buffer *indirectArguments = nullptr);
    ShaderResources resources() const;
    void drawUi();
    void drawMainControls();
    void drawCloudSettings();
    float cloudSeaBlend() const;
    float defaultCloudSize() const;
    bool drawBaseCloudControls(bool showSeaBlend);
    bool drawTextureCloudControls();
    void loadTextureCloudTypes();
    void drawFormationControls();
    void focusFormations();
    void drawTextureInspector();
    void resetCamera();
    void setFormations(std::string_view mode);
    FormationSet loadFormationFile() const;
    void startTiming();
    void stamp(int stage);
    void endTiming();
    std::string diagnostics();
    Options options_;
    WeatherSystem weather_;
    struct CloudOverrides
    {
        // 値を設定した項目だけ天候プリセットの値を上書きする。
        std::optional<float> coverage, density, base, thickness, type, scale, edgeDetail, seaBlend;

        bool active() const
        {
            return coverage || density || base || thickness || type || scale || edgeDetail || seaBlend;
        }
    } cloudOverrides_;
    bool cloudSettingsOpen_ = false, textureCloudPage_ = false;
    std::vector<TextureCloudType> textureCloudTypes_;
    TextureCloudRegionMap cloudTypeMap_, cloudCoverageMap_;
    TextureCloudRegionMap cloudMask_;
    std::array<TextureCloudLayerSettings, textureCloudLayerCount> textureCloudLayers_{};
    int soloTextureCloud_ = -1;
    bool importedCloudLayerMasks_ = false;
    FormationSet formations_;
    Camera camera_;
    std::unique_ptr<World> world_;
    StaticModel model_;
    bool walking_ = false;
    FrameData constants_{};
    ComPtr<ID3D11Device> device_;
    ComPtr<ID3D11DeviceContext> context_;
    ComPtr<IDXGISwapChain> swapchain_;
    ComPtr<ID3D11RenderTargetView> backbuffer_;
    ComPtr<ID3D11Texture2D> depth_;
    ComPtr<ID3D11DepthStencilView> depthView_;
    ComPtr<ID3D11ShaderResourceView> depthSRV_;
    ComPtr<ID3D11DepthStencilView> terrainDepthView_, nearDepthView_, grassShadowView_;
    ComPtr<ID3D11ShaderResourceView> terrainDepthSRV_, nearDepthSRV_, grassShadowSRV_;
    ComPtr<ID3D11Buffer> frameBuffer_, passBuffer_, volumeParams_, vertices_, indices_;
    ComPtr<ID3D11ShaderResourceView> baseNoise_, detailNoise_, towerControl_, cloudWarp_;
    UINT baseNoiseSize_ = 128, detailNoiseSize_ = 128;
    double towerBakeMs_ = 0;
    ComPtr<ID3D11SamplerState> linearClamp_, linearWrap_, shadowSampler_, anisotropicWrap_;
    ComPtr<ID3D11RasterizerState> raster_, meshRaster_, shadowRaster_, meshShadowRaster_;
    ComPtr<ID3D11DepthStencilState> depthOn_, reversedDepth_, depthOff_;
    ComPtr<ID3D11BlendState> rainBlend_;
    ShaderSet shaders_;
    Texture finalColor_, sceneColor_, albedo_, normals_, surface_, weatherMap_, cloudDisplacement_,
        cloudMap_, cloudHeightLut_, shadowMap_, transmittance_, sky_, skyAmbient_, cloudRaw_,
        metaRaw_, reconstruction_, previousReconstruction_, screenVisibility_;
    VolumeTexture cloudOcclusion_, nearCloudLight_, nearCloud_, nearCloudMoment_;
    VolumeTexture lightDensity_, integratedLight_, dawnDensity_;
    Texture repairWork_, repairCount_;
    ComPtr<ID3D11Buffer> repairArgs_;
    ComPtr<ID3D11UnorderedAccessView> repairArgsUav_;
    // 前回を読みながら今回を書けるよう、雲と代表距離の履歴を2組で交互に使う。
    std::array<Texture, 2> history_, historyMeta_;
    Texture antialiasedCloud_, antialiasedMeta_;
    Texture aerialScatter_, aerialTransmittance_, fog_, rain_;
    Texture cloudAerialScatter_, cloudAerialTransmittance_;
    Ui ui_;
    int width_ = 0, height_ = 0, cloudWidth_ = 0, cloudHeight_ = 0, aerialWidth_ = 0,
        aerialHeight_ = 0, shadowSize_ = 0;
    int rawCloudWidth_ = 0, rawCloudHeight_ = 0, cameraCut_ = -1;
    bool checkerActive_ = false, fullCloudRefresh_ = true;
    uint64_t checkerFrames_ = 0, fullCloudFrames_ = 0;
    const char *lastRepairMode_ = "none";
    float previousYaw_ = 0, previousPitch_ = 0;
    double previousTime_ = 0;
    double formationPhase_ = 0;
    DirectX::XMFLOAT4 previousLayer_{};
    UINT indexCount_ = 0;
    uint64_t frameNumber_ = 0;
    int historyIndex_ = 0;
    bool historyValid_ = false, paused_ = false, captureRequested_ = false, timeLapse_ = false;
    bool pointerDown_ = false, pointerPressed_ = false;
    int pointerX_ = 0, pointerY_ = 0;
    float lastElevation_ = 0, lastLightning_ = 0;
    float cachedAerosol_ = -1, cachedCloudDeck_ = -1;
    uint64_t atmosphereUpdates_ = 0;
    DirectX::XMFLOAT4 cachedCloudMapWeather_{-1, -1, -1, -1};
    bool shadowValid_ = false, updateShadow_ = true;
    DirectX::XMFLOAT4 shadowLayer_{}, shadowRegion_{}, shadowSun_{};
    DirectX::XMFLOAT2 shadowWind_{};
    float shadowType_ = -1, shadowControls_ = -1;
    double shadowTime_ = -1;
    DirectX::XMFLOAT3 shadowCamera_{};
    float shadowWarp_ = 0;
    uint64_t shadowUpdates_ = 0;
    struct CloudOcclusionSource
    {
        DirectX::XMFLOAT4 region{}, layer{}, sun{}, wind{};
        DirectX::XMFLOAT2 cameraXZ{};
        float cloudType = 0;
    } cloudOcclusionSource_;
    bool rebuildCloudOcclusion_ = false;
    uint64_t cloudOcclusionUpdates_ = 0;
    struct LightDensitySource
    {
        DirectX::XMFLOAT4 region{}, layer{}, weather{}, shape{}, wind{};
        DirectX::XMFLOAT2 windDirection{}, cameraXZ{};
        float mapSun = 0;
        CloudStyle style = CloudStyle::Classic;
        DirectX::XMFLOAT4 dawnRegion{};
    } lightDensitySource_;
    bool dawnSeaActive_ = false;
    bool dawnCacheActive_ = false, dawnCacheValid_ = false;
    DirectX::XMFLOAT2 dawnCacheCenter_{};
    uint64_t dawnCacheUpdates_ = 0, dawnCacheScrolls_ = 0;
    bool horizonLightGrid_ = false;
    bool rebuildHorizonDensity_ = false, rebuildHorizonLight_ = false;
    uint64_t horizonDensityUpdates_ = 0, horizonLightUpdates_ = 0;
    bool rebuildLightDensity_ = false;
    uint64_t lightDensityUpdates_ = 0;
    bool rebuildIntegratedLight_ = false;
    DirectX::XMFLOAT4 integratedLightSun_{};
    DirectX::XMFLOAT2 integratedLightWind_{};
    float integratedLightSteps_ = 0, integratedLightTop_ = 0;
    uint64_t integratedLightUpdates_ = 0;
    uint64_t nearCloudUpdates_ = 0;
    uint32_t lightningSerial_ = 0;
    DirectX::XMFLOAT3 lightningSource_{}, lightningTarget_{};
    WindOffset previousWind_{};
    DirectX::XMFLOAT3 previousCamera_{};
    DirectX::XMFLOAT4X4 previousVP_{};
    std::string adapter_, status_;
    double cpuMs_ = 0;

    struct Timing
    {
        ComPtr<ID3D11Query> disjoint;
        std::array<ComPtr<ID3D11Query>, 9> stamps;
        bool pending = false;
    };

    std::array<Timing, 6> timing_;
    std::array<double, 8> gpuMs_{};
    // Capture statistics include every resolved frame after startup, including shadow refreshes.
    static constexpr uint64_t gpuWarmupSamples = 32;
    std::array<double, 8> gpuPassSums_{};
    uint64_t timingSamples_ = 0;
    bool timingActive_ = false;
    Timing *activeTiming_ = nullptr;
};

void require(HRESULT result, const char *operation);
void log(const std::string &message);
}
