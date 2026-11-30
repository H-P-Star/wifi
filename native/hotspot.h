#pragma once

#include "store.h"
#include <windows.h>
#include <string>
#include <vector>

struct Source {
    std::wstring id;
    std::wstring label;
};

std::vector<Source> listSources();
void startHotspot(const Settings& settings);
void stopHotspot();
bool hasSession();
void closeHostedNetwork() noexcept;
