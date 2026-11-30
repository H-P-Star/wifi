#pragma once

#include <string>
#include <string_view>

struct Settings {
    std::wstring profile;
    std::wstring ssid = L"WiFi-Own";
    std::wstring password;
    bool legacy = false;
};

Settings loadSettings();
void saveSettings(const Settings& settings);
std::wstring readProtected(const wchar_t* name);
void writeProtected(const wchar_t* name, std::wstring_view value);
void clearProtected(const wchar_t* name);
