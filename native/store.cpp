#include "store.h"

#include <windows.h>
#include <wincrypt.h>
#include <bcrypt.h>
#include <winrt/base.h>
#include <iomanip>
#include <iterator>
#include <memory>
#include <sstream>
#include <vector>

namespace {
constexpr wchar_t keyPath[] = L"Software\\WifiOwn\\Desktop";

void checkRegistry(LSTATUS status) {
    if (status != ERROR_SUCCESS) winrt::throw_hresult(HRESULT_FROM_WIN32(status));
}
}

std::wstring readProtected(const wchar_t* name) {
    DWORD size = 0;
    auto result = RegGetValueW(HKEY_CURRENT_USER, keyPath, name, RRF_RT_REG_BINARY,
                               nullptr, nullptr, &size);
    if (result == ERROR_FILE_NOT_FOUND || result == ERROR_PATH_NOT_FOUND) return {};
    checkRegistry(result);
    std::vector<BYTE> bytes(size);
    checkRegistry(RegGetValueW(HKEY_CURRENT_USER, keyPath, name, RRF_RT_REG_BINARY,
                               nullptr, bytes.data(), &size));
    DATA_BLOB input{size, bytes.data()}, output{};
    winrt::check_bool(CryptUnprotectData(&input, nullptr, nullptr, nullptr, nullptr,
                                        CRYPTPROTECT_UI_FORBIDDEN, &output));
    std::unique_ptr<void, decltype(&LocalFree)> allocation(output.pbData, LocalFree);
    if (output.cbData % sizeof(wchar_t)) winrt::throw_hresult(E_INVALIDARG);
    std::wstring value(reinterpret_cast<wchar_t*>(output.pbData),
                       output.cbData / sizeof(wchar_t));
    SecureZeroMemory(output.pbData, output.cbData);
    return value;
}

void writeProtected(const wchar_t* name, std::wstring_view value) {
    DATA_BLOB input{static_cast<DWORD>(value.size() * sizeof(wchar_t)),
                    reinterpret_cast<BYTE*>(const_cast<wchar_t*>(value.data()))}, output{};
    winrt::check_bool(CryptProtectData(&input, L"WifiOwn", nullptr, nullptr, nullptr,
                                      CRYPTPROTECT_UI_FORBIDDEN, &output));
    std::unique_ptr<void, decltype(&LocalFree)> allocation(output.pbData, LocalFree);
    HKEY key{};
    checkRegistry(RegCreateKeyExW(HKEY_CURRENT_USER, keyPath, 0, nullptr, 0,
                                  KEY_SET_VALUE, nullptr, &key, nullptr));
    auto result = RegSetValueExW(key, name, 0, REG_BINARY, output.pbData, output.cbData);
    RegCloseKey(key);
    checkRegistry(result);
}

void clearProtected(const wchar_t* name) {
    auto result = RegDeleteKeyValueW(HKEY_CURRENT_USER, keyPath, name);
    if (result != ERROR_FILE_NOT_FOUND && result != ERROR_PATH_NOT_FOUND) checkRegistry(result);
}

Settings loadSettings() {
    Settings settings;
    auto data = readProtected(L"Settings");
    if (!data.empty()) {
        std::wistringstream in(data);
        if (!(in >> std::quoted(settings.profile) >> std::quoted(settings.ssid)
                 >> std::quoted(settings.password) >> settings.legacy)) {
            winrt::throw_hresult(E_INVALIDARG);
        }
    } else {
        UCHAR bytes[20]{};
        if (BCryptGenRandom(nullptr, bytes, sizeof(bytes), BCRYPT_USE_SYSTEM_PREFERRED_RNG) != 0) {
            winrt::throw_hresult(E_FAIL);
        }
        constexpr wchar_t alphabet[] = L"ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789";
        for (auto byte : bytes) settings.password += alphabet[byte % (std::size(alphabet) - 1)];
    }
    return settings;
}

void saveSettings(const Settings& settings) {
    std::wostringstream out;
    out << std::quoted(settings.profile) << L' ' << std::quoted(settings.ssid) << L' '
        << std::quoted(settings.password) << L' ' << settings.legacy;
    writeProtected(L"Settings", out.str());
}
