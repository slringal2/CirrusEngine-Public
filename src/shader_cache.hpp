#pragma once
#include <Windows.h>
#include <bcrypt.h>
#include <d3d11shader.h>
#include <d3dcompiler.h>
#include <wrl/client.h>
#include <array>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <limits>
#include <stdexcept>
#include <string>

namespace cirrus::shader_cache
{
using Microsoft::WRL::ComPtr;
using Digest = std::array<unsigned char, 32>;
inline constexpr UINT flags = D3DCOMPILE_ENABLE_STRICTNESS | D3DCOMPILE_OPTIMIZATION_LEVEL3
                            | D3DCOMPILE_WARNINGS_ARE_ERRORS;

inline Digest digest(const void *bytes, size_t size)
{
    Digest result;
    if (size > (std::numeric_limits<ULONG>::max)()
        || BCryptHash(BCRYPT_SHA256_ALG_HANDLE, nullptr, 0,
                      static_cast<PUCHAR>(const_cast<void *>(bytes)), static_cast<ULONG>(size),
                      result.data(), static_cast<ULONG>(result.size())) != 0)
        throw std::runtime_error("Shader cache hash unavailable");
    return result;
}

inline std::string hex(const Digest &hash)
{
    constexpr char digits[] = "0123456789abcdef";
    std::string text;
    for (auto byte : hash)
    {
        text += digits[byte >> 4];
        text += digits[byte & 15];
    }
    return text;
}

// Hash the actual loaded compiler DLL once. Two patched builds with the same API
// version or filename cannot consume each other's bytecode.
inline const std::string &compilerId()
{
    static const auto id = []
    {
        wchar_t path[32768];
        auto module = GetModuleHandleW(D3DCOMPILER_DLL_W);
        DWORD size = module ? GetModuleFileNameW(module, path, ARRAYSIZE(path)) : 0;
        ComPtr<ID3DBlob> image;
        if (!size || size >= ARRAYSIZE(path) || FAILED(D3DReadFileToBlob(path, &image)))
            throw std::runtime_error("Shader compiler identity unavailable");
        return hex(digest(image->GetBufferPointer(), image->GetBufferSize()));
    }();
    return id;
}

struct Header
{
    Digest source, bytecode;
};

inline ComPtr<ID3DBlob> load(const std::filesystem::path &path, const Digest &source)
{
    std::ifstream file(path, std::ios::binary | std::ios::ate);
    auto size = static_cast<std::streamoff>(file.tellg());
    if (size < static_cast<std::streamoff>(sizeof(Header) + 32) || size > 32 * 1024 * 1024)
        return {};
    file.seekg(0);
    Header header;
    ComPtr<ID3DBlob> blob;
    size -= sizeof(Header);
    if (!file.read(reinterpret_cast<char *>(&header), sizeof(header)) || header.source != source
        || FAILED(D3DCreateBlob(static_cast<SIZE_T>(size), &blob)))
        return {};
    auto bytes = static_cast<char *>(blob->GetBufferPointer());
    if (!file.read(bytes, size) || std::memcmp(bytes, "DXBC", 4)
        || digest(bytes, blob->GetBufferSize()) != header.bytecode)
        return {};
    ComPtr<ID3D11ShaderReflection> reflection;
    if (FAILED(D3DReflect(bytes, blob->GetBufferSize(), IID_PPV_ARGS(reflection.GetAddressOf()))))
        return {};
    return blob;
}

inline void save(const std::filesystem::path &path, const Digest &source, ID3DBlob *blob)
{
    Header header{source, digest(blob->GetBufferPointer(), blob->GetBufferSize())};
    // Sibling files keep replacement on one volume. Concurrent compilers never
    // truncate a reader's file, even when reloading the same shader simultaneously.
    auto temp = path;
    temp += L"." + std::to_wstring(GetCurrentProcessId()) + L"."
          + std::to_wstring(GetCurrentThreadId()) + L".tmp";
    std::ofstream file(temp, std::ios::binary | std::ios::trunc);
    file.write(reinterpret_cast<const char *>(&header), sizeof(header));
    file.write(static_cast<const char *>(blob->GetBufferPointer()), blob->GetBufferSize());
    file.close();
    if (!file || !MoveFileExW(temp.c_str(), path.c_str(), MOVEFILE_REPLACE_EXISTING))
        DeleteFileW(temp.c_str());
}

inline ComPtr<ID3DBlob> compile(const std::filesystem::path &path, const char *entry,
                               const char *profile, const D3D_SHADER_MACRO *defines, bool cold)
{
    std::filesystem::path slot;
    Digest key{};
    ComPtr<ID3DBlob> snapshot, shader, errors;
    if (!cold)
    {
        try
        {
            wchar_t local[32768];
            DWORD length = GetEnvironmentVariableW(L"LOCALAPPDATA", local, ARRAYSIZE(local));
            if (length && length < ARRAYSIZE(local))
            {
                auto directory = std::filesystem::path(local) / L"CirrusEngine" / L"ShaderCache-v1";
                std::filesystem::create_directories(directory);
                auto fullPath = std::filesystem::absolute(path).lexically_normal();
                std::string name = fullPath.string();
                ComPtr<ID3DBlob> source, warnings;
                if (SUCCEEDED(D3DReadFileToBlob(fullPath.c_str(), &source))
                    && SUCCEEDED(D3DPreprocess(source->GetBufferPointer(), source->GetBufferSize(),
                        name.c_str(), defines, D3D_COMPILE_STANDARD_FILE_INCLUDE, &snapshot, &warnings))
                    && !warnings)
                {
                    // A slot is bounded per source/entry/profile/macro variant. The key
                    // changes in place when an active transitive include or the compiler changes.
                    std::string identity;
                    const auto append = [&](const char *text)
                    {
                        identity.append(text);
                        identity.push_back('\0');
                    };
                    append(name.c_str());
                    append(entry);
                    append(profile);
                    for (auto m = defines; m && m->Name; ++m)
                    {
                        append(m->Name);
                        append(m->Definition ? m->Definition : "");
                    }
                    auto variant = hex(digest(identity.data(), identity.size()));
                    slot = directory / (variant + ".dxbc");
                    append(compilerId().c_str());
                    append(std::to_string(flags).c_str());
                    identity.append(static_cast<const char *>(snapshot->GetBufferPointer()), snapshot->GetBufferSize());
                    key = digest(identity.data(), identity.size());
                    if (auto cached = load(slot, key))
                        return cached;
                }
                else
                    snapshot.Reset();
            }
        }
        catch (const std::exception &)
        {
            // An unavailable or read-only cache must never prevent a normal compile.
            slot.clear();
            snapshot.Reset();
        }
    }
    HRESULT hr = E_FAIL;
    if (snapshot)
        hr = D3DCompile(snapshot->GetBufferPointer(), snapshot->GetBufferSize(), nullptr, nullptr,
                        nullptr, entry, profile, flags, 0, &shader, &errors);
    if (FAILED(hr))
    {
        // Preserve native diagnostics and include handling if preprocessing is
        // unavailable (for example an unrepresentable source name on this locale).
        slot.clear();
        shader.Reset();
        errors.Reset();
        hr = D3DCompileFromFile(path.c_str(), defines, D3D_COMPILE_STANDARD_FILE_INCLUDE, entry,
                                profile, flags, 0, &shader, &errors);
    }
    if (FAILED(hr))
        throw std::runtime_error(path.filename().string() + " / " + entry + ": "
            + (errors ? std::string(static_cast<char *>(errors->GetBufferPointer()), errors->GetBufferSize())
                      : "HLSL compilation failed"));
    if (!slot.empty())
    {
        try
        {
            save(slot, key, shader.Get());
        }
        catch (const std::exception &)
        {
            // The compiled shader remains usable if storage or hashing fails.
        }
    }
    return shader;
}
}
