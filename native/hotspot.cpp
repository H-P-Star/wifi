#include <winsock2.h>
#include "hotspot.h"

#include <iphlpapi.h>
#include <netcon.h>
#include <wlanapi.h>
#include <winsvc.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Foundation.Metadata.h>
#include <winrt/Windows.Networking.Connectivity.h>
#include <winrt/Windows.Networking.NetworkOperators.h>
#include <algorithm>
#include <chrono>
#include <cstring>
#include <iomanip>
#include <iterator>
#include <memory>
#include <sstream>
#include <type_traits>

using namespace winrt;
using namespace Windows::Networking::Connectivity;
using namespace Windows::Networking::NetworkOperators;

namespace {
constexpr wchar_t sessionName[] = L"Session";
HANDLE wlan{};
bool hostedStarted{};

struct Session {
    bool legacy{};
    std::wstring profile, ssid, previousSsid, previousPassword, privateId;
    int band{}, authentication{-1};
    bool ownsPublic{}, ownsPrivate{};

    void save() const {
        std::wostringstream out;
        out << legacy << L' ' << std::quoted(profile) << L' ' << std::quoted(ssid) << L' '
            << std::quoted(previousSsid) << L' ' << std::quoted(previousPassword) << L' '
            << band << L' ' << authentication << L' ' << std::quoted(privateId) << L' '
            << ownsPublic << L' ' << ownsPrivate;
        writeProtected(sessionName, out.str());
    }
};

std::wstring guidText(const GUID& id) {
    wchar_t text[39]{};
    StringFromGUID2(id, text, static_cast<int>(std::size(text)));
    return text;
}

std::wstring profileId(const ConnectionProfile& profile) {
    return guidText(profile.NetworkAdapter().NetworkAdapterId());
}

ConnectionProfile findProfile(const std::wstring& id) {
    for (auto const& profile : NetworkInformation::GetConnectionProfiles()) {
        if (profile.NetworkAdapter() && profileId(profile) == id) return profile;
    }
    throw hresult_error(E_FAIL, L"Выбранное подключение Windows сейчас недоступно.");
}

template<class Async>
auto waitFor(const Async& operation) {
    if (operation.wait_for(std::chrono::seconds(45)) == winrt::Windows::Foundation::AsyncStatus::Started) {
        operation.Cancel();
        throw hresult_error(HRESULT_FROM_WIN32(ERROR_TIMEOUT), L"Windows не завершила операцию за 45 секунд.");
    }
    return operation.GetResults();
}

bool hasAuthenticationKind() {
    return winrt::Windows::Foundation::Metadata::ApiInformation::IsPropertyPresent(
        L"Windows.Networking.NetworkOperators.NetworkOperatorTetheringAccessPointConfiguration",
        L"AuthenticationKind");
}

void checkTethering(const NetworkOperatorTetheringOperationResult& result) {
    if (result.Status() != TetheringOperationStatus::Success) {
        throw hresult_error(E_FAIL, hstring(std::wstring(L"Mobile Hotspot, код ") +
            std::to_wstring(static_cast<int>(result.Status())) + L": " + result.AdditionalErrorMessage().c_str()));
    }
}

void checkWin32(DWORD result) {
    if (result != ERROR_SUCCESS) throw_hresult(HRESULT_FROM_WIN32(result));
}

void ensureWlanService() {
    using ServiceHandle = std::unique_ptr<std::remove_pointer_t<SC_HANDLE>, decltype(&CloseServiceHandle)>;
    ServiceHandle manager(OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT), CloseServiceHandle);
    if (!manager) throw_last_error();
    ServiceHandle service(OpenServiceW(manager.get(), L"WlanSvc", SERVICE_QUERY_STATUS | SERVICE_START),
                          CloseServiceHandle);
    if (!service) throw_last_error();
    SERVICE_STATUS status{};
    check_bool(QueryServiceStatus(service.get(), &status));
    if (status.dwCurrentState == SERVICE_RUNNING) return;
    if (status.dwCurrentState != SERVICE_START_PENDING && !StartServiceW(service.get(), 0, nullptr)) {
        auto code = GetLastError();
        if (code != ERROR_SERVICE_ALREADY_RUNNING) checkWin32(code);
    }
    for (int attempts = 0; attempts < 40; ++attempts) {
        check_bool(QueryServiceStatus(service.get(), &status));
        if (status.dwCurrentState == SERVICE_RUNNING) return;
        if (status.dwCurrentState == SERVICE_STOPPED) break;
        Sleep(250);
    }
    throw hresult_error(E_FAIL, L"Служба автонастройки WLAN не запустилась.");
}

HANDLE wlanHandle() {
    if (!wlan) {
        DWORD version{};
        checkWin32(WlanOpenHandle(2, nullptr, &version, &wlan));
    }
    return wlan;
}

using HostedStatus = std::unique_ptr<WLAN_HOSTED_NETWORK_STATUS, decltype(&WlanFreeMemory)>;

HostedStatus hostedStatus() {
    WLAN_HOSTED_NETWORK_STATUS* status{};
    checkWin32(WlanHostedNetworkQueryStatus(wlanHandle(), &status, nullptr));
    return HostedStatus(status, WlanFreeMemory);
}

struct Sharing {
    std::wstring id;
    com_ptr<INetSharingConfiguration> config;
    int role = -1;
};

struct Variant {
    VARIANT value{};
    ~Variant() { VariantClear(&value); }
};

std::vector<Sharing> connections() {
    auto manager = create_instance<INetSharingManager>(__uuidof(NetSharingManager));
    com_ptr<INetSharingEveryConnectionCollection> collection;
    check_hresult(manager->get_EnumEveryConnection(collection.put()));
    com_ptr<::IUnknown> unknown;
    check_hresult(collection->get__NewEnum(unknown.put()));
    auto list = unknown.as<IEnumVARIANT>();
    std::vector<Sharing> result;
    for (;;) {
        Variant item;
        auto next = list->Next(1, &item.value, nullptr);
        check_hresult(next);
        if (next == S_FALSE) break;
        ::IUnknown* object = item.value.vt == VT_UNKNOWN ? item.value.punkVal :
                           item.value.vt == VT_DISPATCH ? item.value.pdispVal : nullptr;
        if (!object) throw_hresult(E_UNEXPECTED);
        com_ptr<INetConnection> connection;
        check_hresult(object->QueryInterface(IID_PPV_ARGS(connection.put())));
        com_ptr<INetConnectionProps> properties;
        check_hresult(manager->get_NetConnectionProps(connection.get(), properties.put()));
        Sharing entry;
        BSTR id{};
        check_hresult(properties->get_Guid(&id));
        std::unique_ptr<wchar_t, decltype(&SysFreeString)> ownedId(id, SysFreeString);
        if (!id) throw_hresult(E_UNEXPECTED);
        GUID parsed{};
        check_hresult(CLSIDFromString(id, &parsed));
        entry.id = guidText(parsed);
        check_hresult(manager->get_INetSharingConfigurationForINetConnection(connection.get(), entry.config.put()));
        VARIANT_BOOL enabled{};
        check_hresult(entry.config->get_SharingEnabled(&enabled));
        if (enabled) {
            SHARINGCONNECTIONTYPE type{};
            check_hresult(entry.config->get_SharingConnectionType(&type));
            entry.role = static_cast<int>(type);
        }
        result.push_back(std::move(entry));
    }
    return result;
}

const Sharing& findSharing(const std::vector<Sharing>& all, const std::wstring& id) {
    auto item = std::find_if(all.begin(), all.end(), [&](auto const& entry) { return entry.id == id; });
    if (item == all.end()) throw hresult_error(E_FAIL, L"Windows не нашла сетевой интерфейс для общего доступа.");
    return *item;
}

void restoreSharing(const std::vector<Sharing>& all, const std::wstring& id, int expected) {
    auto const& entry = findSharing(all, id);
    if (entry.role == expected) check_hresult(entry.config->DisableSharing());
    else if (entry.role != -1) {
        throw hresult_error(E_FAIL, L"Параметры общего доступа изменились вне WifiOwn.");
    }
}

void startLegacy(Session& session, const Settings& settings, const std::string& ssid) {
    if (hostedStatus()->HostedNetworkState == wlan_hosted_network_active) {
        throw hresult_error(E_FAIL, L"Hosted Network уже работает.");
    }
    WLAN_HOSTED_NETWORK_REASON reason{};
    checkWin32(WlanHostedNetworkInitSettings(wlanHandle(), &reason, nullptr));
    BOOL enabled = TRUE;
    checkWin32(WlanHostedNetworkSetProperty(wlanHandle(), wlan_hosted_network_opcode_enable,
                                          sizeof(enabled), &enabled, &reason, nullptr));
    WLAN_HOSTED_NETWORK_CONNECTION_SETTINGS config{};
    config.hostedNetworkSSID.uSSIDLength = static_cast<ULONG>(ssid.size());
    memcpy(config.hostedNetworkSSID.ucSSID, ssid.data(), ssid.size());
    config.dwMaxNumberOfPeers = 8;
    checkWin32(WlanHostedNetworkSetProperty(wlanHandle(), wlan_hosted_network_opcode_connection_settings,
                                          sizeof(config), &config, &reason, nullptr));
    std::string key(settings.password.begin(), settings.password.end());
    checkWin32(WlanHostedNetworkSetSecondaryKey(wlanHandle(), static_cast<DWORD>(key.size() + 1),
                                               reinterpret_cast<PUCHAR>(key.data()), TRUE, FALSE, &reason, nullptr));
    SecureZeroMemory(key.data(), key.size());
    session.save();
    checkWin32(WlanHostedNetworkStartUsing(wlanHandle(), &reason, nullptr));
    hostedStarted = true;
    auto status = hostedStatus();
    if (status->HostedNetworkState != wlan_hosted_network_active) throw_hresult(E_FAIL);
    session.privateId = guidText(status->IPDeviceID);
    auto all = connections();
    auto const& upstream = findSharing(all, session.profile);
    auto const& wifi = findSharing(all, session.privateId);
    if (session.profile == session.privateId) throw_hresult(E_INVALIDARG);
    for (auto const& entry : all) {
        if (entry.role != -1 && !(entry.id == upstream.id && entry.role == 0) &&
            !(entry.id == wifi.id && entry.role == 1)) {
            throw hresult_error(E_FAIL, L"Общий доступ уже настроен другой программой.");
        }
    }
    if (upstream.role == -1) {
        session.ownsPublic = true;
        session.save();
        check_hresult(upstream.config->EnableSharing(ICSSHARINGTYPE_PUBLIC));
    }
    if (wifi.role == -1) {
        session.ownsPrivate = true;
        session.save();
        check_hresult(wifi.config->EnableSharing(ICSSHARINGTYPE_PRIVATE));
    }
}
}

bool hasSession() {
    return !readProtected(sessionName).empty();
}

std::vector<Source> listSources() {
    ULONG bytes = 0;
    std::vector<BYTE> buffer;
    constexpr ULONG flags = GAA_FLAG_SKIP_UNICAST | GAA_FLAG_SKIP_ANYCAST |
                            GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER;
    ULONG result = GetAdaptersAddresses(AF_UNSPEC, flags, nullptr, nullptr, &bytes);
    if (result == ERROR_BUFFER_OVERFLOW) {
        buffer.resize(bytes);
        result = GetAdaptersAddresses(AF_UNSPEC, flags, nullptr,
                                      reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.data()), &bytes);
    }
    std::vector<Source> sources;
    for (auto const& profile : NetworkInformation::GetConnectionProfiles()) {
        if (!profile.NetworkAdapter()) continue;
        Source source{profileId(profile), profile.ProfileName().c_str()};
        if (result == ERROR_SUCCESS) {
            for (auto nic = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.data()); nic; nic = nic->Next) {
                std::string adapterId(nic->AdapterName);
                std::wstring id(adapterId.begin(), adapterId.end());
                if (_wcsicmp(source.id.c_str(), id.c_str()) == 0) {
                    source.label = std::wstring(nic->FriendlyName) + L" — " + nic->Description;
                    break;
                }
            }
        }
        sources.push_back(std::move(source));
    }
    return sources;
}

void startHotspot(const Settings& settings) {
    if (hasSession()) throw hresult_error(E_FAIL, L"Сначала останови предыдущую сессию.");
    auto ssid = to_string(hstring(settings.ssid));
    if (ssid.empty() || ssid.size() > 32 ||
        std::any_of(ssid.begin(), ssid.end(), [](unsigned char c) { return c < 32 || c == 127; }) ||
        settings.password.size() < 8 || settings.password.size() > 63 ||
        std::any_of(settings.password.begin(), settings.password.end(),
                    [](wchar_t c) { return c < 32 || c > 126; })) {
        throw hresult_error(E_INVALIDARG, L"SSID должен занимать 1–32 байта UTF-8, пароль — 8–63 печатных ASCII-символа.");
    }
    auto profile = findProfile(settings.profile);
    ensureWlanService();
    Session session;
    session.legacy = settings.legacy;
    session.profile = settings.profile;
    session.ssid = settings.ssid;
    try {
        if (session.legacy) {
            startLegacy(session, settings, ssid);
            return;
        }
        auto manager = NetworkOperatorTetheringManager::CreateFromConnectionProfile(profile);
        if (manager.TetheringOperationalState() != TetheringOperationalState::Off) {
            throw hresult_error(E_FAIL, L"В Windows уже работает мобильный хот-спот.");
        }
        auto previous = manager.GetCurrentAccessPointConfiguration();
        session.previousSsid = previous.Ssid().c_str();
        session.previousPassword = previous.Passphrase().c_str();
        session.band = static_cast<int>(previous.Band());
        if (hasAuthenticationKind()) session.authentication = static_cast<int>(previous.AuthenticationKind());

        NetworkOperatorTetheringAccessPointConfiguration config;
        config.Ssid(hstring(settings.ssid));
        config.Passphrase(hstring(settings.password));
        config.Band(TetheringWiFiBand::TwoPointFourGigahertz);
        if (session.authentication != -1) config.AuthenticationKind(TetheringWiFiAuthenticationKind::Wpa2);
        session.save();
        waitFor(manager.ConfigureAccessPointAsync(config));
        checkTethering(waitFor(manager.StartTetheringAsync()));
    } catch (...) {
        try { stopHotspot(); } catch (...) { /* Stop remains available for recovery. */ }
        throw;
    }
}

void stopHotspot() {
    auto data = readProtected(sessionName);
    if (data.empty()) return;
    Session session;
    std::wistringstream in(data);
    if (!(in >> session.legacy >> std::quoted(session.profile) >> std::quoted(session.ssid)
          >> std::quoted(session.previousSsid) >> std::quoted(session.previousPassword)
          >> session.band >> session.authentication >> std::quoted(session.privateId)
          >> session.ownsPublic >> session.ownsPrivate)) throw_hresult(E_INVALIDARG);
    if (session.legacy) {
        if (session.ownsPublic || session.ownsPrivate) {
            auto all = connections();
            if (session.ownsPrivate) restoreSharing(all, session.privateId, 1);
            if (session.ownsPublic) restoreSharing(all, session.profile, 0);
        }
        if (hostedStarted) {
            WLAN_HOSTED_NETWORK_REASON reason{};
            checkWin32(WlanHostedNetworkStopUsing(wlanHandle(), &reason, nullptr));
        }
        closeHostedNetwork();
    } else {
        auto manager = NetworkOperatorTetheringManager::CreateFromConnectionProfile(findProfile(session.profile));
        if (manager.TetheringOperationalState() != TetheringOperationalState::Off) {
            if (std::wstring_view(manager.GetCurrentAccessPointConfiguration().Ssid()) != session.ssid) {
                throw hresult_error(E_FAIL, L"Активную точку изменила другая программа.");
            }
            checkTethering(waitFor(manager.StopTetheringAsync()));
        }
        NetworkOperatorTetheringAccessPointConfiguration previous;
        previous.Ssid(hstring(session.previousSsid));
        previous.Passphrase(hstring(session.previousPassword));
        previous.Band(static_cast<TetheringWiFiBand>(session.band));
        if (session.authentication != -1 && hasAuthenticationKind()) {
            previous.AuthenticationKind(static_cast<TetheringWiFiAuthenticationKind>(session.authentication));
        }
        waitFor(manager.ConfigureAccessPointAsync(previous));
    }
    clearProtected(sessionName);
}

void closeHostedNetwork() noexcept {
    if (wlan) WlanCloseHandle(wlan, nullptr);
    wlan = nullptr;
    hostedStarted = false;
}
