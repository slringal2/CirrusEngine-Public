// Renderer::canUseDawnSea が保証したゼロ寄与の項だけを除く。
// 主レイと履歴棄却後の補修レイは同じ密度・光学厚・ステップ列を使う。
#define CIRRUS_DAWN_SEA 1
#include "clouds.hlsl"
