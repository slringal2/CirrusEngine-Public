Texture2D<uint> RepairMask : register(t19);
Texture2D<uint> CountInput : register(t52);
RWTexture2D<uint> PackedOutput : register(u0);
RWTexture2D<uint> CountOutput : register(u1);
RWBuffer<uint> IndirectArgs : register(u0);

groupshared uint rowBits[2];
groupshared uint first;

// All 64 lanes cover distinct pixels, including partial edge groups. The ordering
// within an 8x8 tile is spatially stable; one global allocation serves the tile.
[numthreads(8, 8, 1)]
void BuildRepairWorkCS(uint3 id : SV_DispatchThreadID, uint lane : SV_GroupIndex)
{
    if (lane < 2)
        rowBits[lane] = 0;
    GroupMemoryBarrierWithGroupSync();
    uint2 size;
    RepairMask.GetDimensions(size.x, size.y);
    bool needed = all(id.xy < size) && (RepairMask.Load(int3(id.xy, 0)) & 3u) == 2u;
    uint bit = 1u << (lane & 31u);
    if (needed)
        InterlockedOr(rowBits[lane >> 5], bit);
    GroupMemoryBarrierWithGroupSync();
    if (lane == 0)
    {
        uint count = countbits(rowBits[0]) + countbits(rowBits[1]);
        if (count > 0)
            InterlockedAdd(CountOutput[uint2(0, 0)], count, first);
    }
    GroupMemoryBarrierWithGroupSync();
    if (needed)
    {
        uint rank = countbits(rowBits[lane >> 5] & (bit - 1));
        if (lane >= 32)
            rank += countbits(rowBits[0]);
        uint index = first + rank;
        PackedOutput[uint2(index % size.x, index / size.x)] = id.x | (id.y << 16);
    }
}

[numthreads(1, 1, 1)]
void BuildRepairArgsCS()
{
    uint groups = (CountInput.Load(int3(0, 0, 0)) + 63u) / 64u;
    // DispatchIndirect has a 65,535-group limit per axis. At 8K the entire
    // logical image can require 518,400 groups. Rows of 1,024 stay within it.
    IndirectArgs[0] = min(groups, 1024u);
    IndirectArgs[1] = (groups + 1023u) / 1024u;
    IndirectArgs[2] = 1;
}
