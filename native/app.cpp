#include "hotspot.h"

#include <sddl.h>
#include <shellapi.h>
#include <windowsx.h>
#include <winrt/base.h>
#include <chrono>
#include <future>
#include <memory>
#include <iterator>
#include <utility>

#pragma comment(linker, "\"/manifestdependency:type='win32' name='Microsoft.Windows.Common-Controls' version='6.0.0.0' processorArchitecture='*' publicKeyToken='6595b64144ccf1df' language='*'\"")

namespace {
constexpr wchar_t className[] = L"WifiOwn.Desktop.Window";
constexpr wchar_t mutexName[] = L"Local\\WifiOwn-Controller";
constexpr UINT trayMessage = WM_APP + 1;
constexpr UINT_PTR operationTimer = 1;
constexpr int windowWidth = 520;
constexpr int windowHeight = 440;
constexpr COLORREF windowBackground = RGB(243, 246, 251);
constexpr COLORREF cardBackground = RGB(255, 255, 255);
constexpr COLORREF ink = RGB(17, 24, 39);
constexpr COLORREF muted = RGB(71, 85, 105);
constexpr COLORREF accent = RGB(37, 99, 235);
enum Command { Refresh = 100, Toggle, Stop, Hide, Open, Exit, Reveal };
enum class Operation { Refresh, Start, Stop, Exit };

struct Result {
    std::vector<Source> sources;
    std::wstring error;
    bool session = false;
};

std::wstring errorText() {
    try { throw; }
    catch (const winrt::hresult_error& error) { return error.message().c_str(); }
    catch (const std::exception& error) { return winrt::to_hstring(error.what()).c_str(); }
    catch (...) { return L"Неизвестная ошибка."; }
}

bool administrator() {
    SID_IDENTIFIER_AUTHORITY authority = SECURITY_NT_AUTHORITY;
    PSID sid{};
    if (!AllocateAndInitializeSid(&authority, 2, SECURITY_BUILTIN_DOMAIN_RID,
            DOMAIN_ALIAS_RID_ADMINS, 0, 0, 0, 0, 0, 0, &sid)) return false;
    BOOL member{};
    CheckTokenMembership(nullptr, sid, &member);
    FreeSid(sid);
    return member != FALSE;
}

winrt::handle currentToken(DWORD access) {
    winrt::handle token;
    HANDLE raw{};
    winrt::check_bool(OpenProcessToken(GetCurrentProcess(), access, &raw));
    token.attach(raw);
    return token;
}

std::wstring userSid() {
    auto token = currentToken(TOKEN_QUERY);
    DWORD bytes{};
    GetTokenInformation(token.get(), TokenUser, nullptr, 0, &bytes);
    std::vector<BYTE> buffer(bytes);
    winrt::check_bool(GetTokenInformation(token.get(), TokenUser, buffer.data(), bytes, &bytes));
    LPWSTR sid{};
    winrt::check_bool(ConvertSidToStringSidW(reinterpret_cast<TOKEN_USER*>(buffer.data())->User.Sid, &sid));
    std::unique_ptr<void, decltype(&LocalFree)> allocation(sid, LocalFree);
    return sid;
}

std::wstring controlText(HWND control) {
    auto count = GetWindowTextLengthW(control);
    std::wstring text(static_cast<size_t>(count) + 1, L'\0');
    text.resize(GetWindowTextW(control, text.data(), count + 1));
    return text;
}

class App {
public:
    HWND window{};
    UINT showMessage{}, explorerRestart{};
    bool sourcesLoaded{};
    bool resumeStart{};
    Settings settings;
    bool session{};
    ~App();
    void initialize(HINSTANCE instance);
    void paint(HDC dc) const;
    void drawButton(const DRAWITEMSTRUCT& item) const;
    HBRUSH labelColors(HDC dc, HWND label) const;
    bool highContrast() const;
    void show();
    void begin(Operation operation);
    void poll();
    void command(int id);
    void tray(bool add);

private:
    HWND sourceBox{}, engineBox{}, ssidBox{}, passwordBox{}, status{};
    HWND toggle{}, refresh{}, title{};
    HICON icon{}, headingIcon{};
    HFONT bodyFont{}, titleFont{};
    COLORREF statusColor = muted;
    bool trayReady{};
    std::vector<Source> sources;
    std::future<Result> pending;
    Operation current{};
    HWND control(const wchar_t* type, const wchar_t* text, DWORD style,
                 int x, int y, int width, int height, int id = 0);
    void controls();
    void setStatus(const wchar_t* message, COLORREF color = muted);
    void elevate(const wchar_t* action);
};

HWND App::control(const wchar_t* type, const wchar_t* text, DWORD style,
                  int x, int y, int width, int height, int id) {
    auto child = CreateWindowExW(0, type, text, WS_CHILD | WS_VISIBLE | style,
        x, y, width, height, window, reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)), nullptr, nullptr);
    winrt::check_bool(child != nullptr);
    SendMessageW(child, WM_SETFONT, reinterpret_cast<WPARAM>(bodyFont), FALSE);
    return child;
}

App::~App() {
    if (icon) DestroyIcon(icon);
    if (headingIcon) DestroyIcon(headingIcon);
    if (bodyFont && bodyFont != reinterpret_cast<HFONT>(GetStockObject(DEFAULT_GUI_FONT))) DeleteObject(bodyFont);
    if (titleFont && titleFont != bodyFont) DeleteObject(titleFont);
}

void App::initialize(HINSTANCE instance) {
    bodyFont = CreateFontW(-16, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                           OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, 0, L"Segoe UI");
    if (!bodyFont) bodyFont = reinterpret_cast<HFONT>(GetStockObject(DEFAULT_GUI_FONT));
    titleFont = CreateFontW(-29, 0, 0, 0, FW_SEMIBOLD, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                            OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, 0, L"Segoe UI");
    if (!titleFont) titleFont = bodyFont;

    auto loadIcon = [instance](int width, int height) {
        return static_cast<HICON>(LoadImageW(instance, MAKEINTRESOURCEW(1), IMAGE_ICON,
                                            width, height, 0));
    };
    icon = loadIcon(GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON));
    winrt::check_bool(icon != nullptr);
    headingIcon = loadIcon(44, 44);
    SendMessageW(window, WM_SETICON, ICON_SMALL, reinterpret_cast<LPARAM>(icon));
    SendMessageW(window, WM_SETICON, ICON_BIG, reinterpret_cast<LPARAM>(LoadIconW(instance, MAKEINTRESOURCEW(1))));
    title = control(L"STATIC", L"WifiOwn", 0, 81, 33, 410, 38);
    SendMessageW(title, WM_SETFONT, reinterpret_cast<WPARAM>(titleFont), FALSE);

    control(L"STATIC", L"Подключение с интернетом", 0, 44, 110, 430, 22);
    sourceBox = control(L"COMBOBOX", L"", CBS_DROPDOWNLIST | WS_TABSTOP | WS_VSCROLL,
                        44, 137, 316, 250);
    SendMessageW(sourceBox, CB_SETDROPPEDWIDTH, 432, 0);
    refresh = control(L"BUTTON", L"Обновить", WS_TABSTOP, 371, 136, 105, 28, Refresh);
    control(L"STATIC", L"Режим раздачи", 0, 44, 178, 430, 22);
    engineBox = control(L"COMBOBOX", L"", CBS_DROPDOWNLIST | WS_TABSTOP, 44, 205, 432, 100);
    ComboBox_AddString(engineBox, L"Mobile Hotspot (2,4 ГГц)");
    ComboBox_AddString(engineBox, L"Hosted Network");
    ComboBox_SetCurSel(engineBox, settings.legacy ? 1 : 0);
    control(L"STATIC", L"Имя сети", 0, 44, 246, 206, 22);
    control(L"STATIC", L"Пароль Wi-Fi", 0, 268, 246, 208, 22);
    ssidBox = control(L"EDIT", settings.ssid.c_str(), WS_BORDER | WS_TABSTOP | ES_AUTOHSCROLL,
                       44, 273, 206, 26);
    passwordBox = control(L"EDIT", settings.password.c_str(), WS_BORDER | WS_TABSTOP | ES_AUTOHSCROLL | ES_PASSWORD,
                           268, 273, 208, 26);
    Edit_LimitText(ssidBox, 32);
    Edit_LimitText(passwordBox, 63);
    control(L"BUTTON", L"Показать пароль", BS_AUTOCHECKBOX | WS_TABSTOP,
            268, 310, 208, 24, Reveal);

    status = control(L"STATIC", L"", 0, 44, 374, 244, 48);
    toggle = control(L"BUTTON", L"Включить раздачу", WS_TABSTOP | BS_OWNERDRAW,
                     310, 368, 186, 42, Toggle);
    if (session) setStatus(L"Есть предыдущая сессия раздачи. Её можно остановить.", RGB(161, 98, 7));
    else setStatus(L"Раздача выключена");
    controls();
    tray(true);
}

bool App::highContrast() const {
    HIGHCONTRASTW settings{sizeof(HIGHCONTRASTW)};
    return SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(settings), &settings, 0) &&
           (settings.dwFlags & HCF_HIGHCONTRASTON);
}

void App::paint(HDC dc) const {
    const bool contrast = highContrast();
    RECT client{};
    GetClientRect(window, &client);
    auto saved = SaveDC(dc);
    auto brush = reinterpret_cast<HBRUSH>(GetStockObject(DC_BRUSH));
    SetDCBrushColor(dc, contrast ? GetSysColor(COLOR_WINDOW) : windowBackground);
    FillRect(dc, &client, brush);
    SelectObject(dc, brush);
    SelectObject(dc, GetStockObject(NULL_PEN));
    SetDCBrushColor(dc, contrast ? GetSysColor(COLOR_WINDOW) : cardBackground);
    RoundRect(dc, 24, 91, 496, 350, 16, 16);
    SetDCBrushColor(dc, contrast ? GetSysColor(COLOR_WINDOWTEXT) : statusColor);
    Ellipse(dc, 25, 380, 35, 390);
    if (headingIcon) DrawIconEx(dc, 24, 28, headingIcon, 44, 44, 0, nullptr, DI_NORMAL);
    RestoreDC(dc, saved);
}

HBRUSH App::labelColors(HDC dc, HWND label) const {
    const bool contrast = highContrast();
    const bool outsideCard = label == title || label == status;
    const auto background = contrast ? GetSysColor(COLOR_WINDOW) :
                            outsideCard ? windowBackground : cardBackground;
    COLORREF text = contrast ? GetSysColor(COLOR_WINDOWTEXT) : label == status ? muted : ink;
    if (label == ssidBox || label == passwordBox) text = GetSysColor(COLOR_GRAYTEXT);
    SetBkMode(dc, OPAQUE);
    SetBkColor(dc, background);
    SetTextColor(dc, text);
    SetDCBrushColor(dc, background);
    return reinterpret_cast<HBRUSH>(GetStockObject(DC_BRUSH));
}

void App::drawButton(const DRAWITEMSTRUCT& item) const {
    const bool contrast = highContrast();
    const bool disabled = (item.itemState & ODS_DISABLED) != 0;
    const bool pressed = (item.itemState & ODS_SELECTED) != 0;
    auto dc = item.hDC;
    auto rect = item.rcItem;
    auto saved = SaveDC(dc);
    auto brush = reinterpret_cast<HBRUSH>(GetStockObject(DC_BRUSH));
    SetDCBrushColor(dc, contrast ? GetSysColor(COLOR_WINDOW) : windowBackground);
    FillRect(dc, &rect, brush);
    SelectObject(dc, brush);
    SelectObject(dc, GetStockObject(NULL_PEN));
    const COLORREF fill = disabled ? RGB(226, 232, 240) :
        pressed ? RGB(30, 64, 175) : accent;
    SetDCBrushColor(dc, contrast ? GetSysColor(disabled ? COLOR_BTNFACE : COLOR_HIGHLIGHT) : fill);
    RoundRect(dc, rect.left, rect.top, rect.right, rect.bottom, 12, 12);

    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, contrast ? GetSysColor(disabled ? COLOR_GRAYTEXT : COLOR_HIGHLIGHTTEXT) :
                 disabled ? muted : cardBackground);
    SelectObject(dc, bodyFont);
    wchar_t text[64]{};
    GetWindowTextW(item.hwndItem, text, static_cast<int>(std::size(text)));
    DrawTextW(dc, text, -1, &rect, DT_CENTER | DT_VCENTER | DT_SINGLELINE);
    if (item.itemState & ODS_FOCUS) {
        InflateRect(&rect, -4, -4);
        DrawFocusRect(dc, &rect);
    }
    RestoreDC(dc, saved);
}

void App::setStatus(const wchar_t* message, COLORREF color) {
    statusColor = color;
    SetWindowTextW(status, message);
    RECT footer{24, 368, 288, 423};
    InvalidateRect(window, &footer, FALSE);
}

void App::tray(bool add) {
    NOTIFYICONDATAW data{sizeof(data)};
    data.hWnd = window;
    data.uID = 1;
    data.uFlags = NIF_ICON | NIF_TIP | NIF_MESSAGE;
    data.uCallbackMessage = trayMessage;
    data.hIcon = icon;
    wcscpy_s(data.szTip, L"WifiOwn");
    trayReady = Shell_NotifyIconW(add ? NIM_ADD : NIM_DELETE, &data) && add;
}

void App::show() {
    ShowWindow(window, SW_RESTORE);
    SetForegroundWindow(window);
    if (!sourcesLoaded && !pending.valid() && !session) begin(Operation::Refresh);
}

void App::controls() {
    const bool idle = !pending.valid();
    for (auto item : {sourceBox, engineBox, ssidBox, passwordBox, refresh}) EnableWindow(item, idle && !session);
    SetWindowTextW(toggle, session ? L"Остановить раздачу" : L"Включить раздачу");
    EnableWindow(toggle, idle && (session || ComboBox_GetCurSel(sourceBox) != CB_ERR));
    InvalidateRect(toggle, nullptr, FALSE);
}

void App::elevate(const wchar_t* action) {
    wchar_t executable[32768]{};
    auto count = GetModuleFileNameW(nullptr, executable, static_cast<DWORD>(std::size(executable)));
    if (!count || count == std::size(executable)) winrt::throw_last_error();
    auto args = std::wstring(action) + L" " + userSid();
    SHELLEXECUTEINFOW info{sizeof(info)};
    info.fMask = SEE_MASK_NOASYNC;
    info.lpVerb = L"runas";
    info.lpFile = executable;
    info.lpParameters = args.c_str();
    info.nShow = SW_SHOWNORMAL;
    winrt::check_bool(ShellExecuteExW(&info));
    DestroyWindow(window);
}

void App::begin(Operation operation) {
    if (pending.valid()) return;
    if (operation == Operation::Start) {
        auto selected = ComboBox_GetCurSel(sourceBox);
        if (selected == CB_ERR) return;
        settings = {sources.at(static_cast<size_t>(selected)).id, controlText(ssidBox),
                    controlText(passwordBox), ComboBox_GetCurSel(engineBox) == 1};
        saveSettings(settings);
    }
    if (!administrator()) {
        if (operation == Operation::Start) { elevate(L"--start"); return; }
        if (session) {
            if (operation == Operation::Stop) { elevate(L"--stop"); return; }
            if (operation == Operation::Exit) { elevate(L"--exit"); return; }
        }
    }
    if (operation == Operation::Refresh) sourcesLoaded = true;
    current = operation;
    winrt::check_bool(SetTimer(window, operationTimer, 100, nullptr) != 0);
    pending = std::async(std::launch::async, [operation, chosen = settings, existing = session] {
        Result result;
        result.session = existing;
        try {
            winrt::init_apartment();
            try {
                if (operation == Operation::Refresh) result.sources = listSources();
                else if (operation == Operation::Start) startHotspot(chosen);
                else if (existing) stopHotspot();
            } catch (...) { result.error = errorText(); }
            try { result.session = hasSession(); }
            catch (...) { if (result.error.empty()) result.error = errorText(); }
            winrt::uninit_apartment();
        } catch (...) { result.error = errorText(); }
        return result;
    });
    setStatus(current == Operation::Refresh ? L"Обновление списка подключений…" :
              L"Windows выполняет операцию…", RGB(161, 98, 7));
    controls();
}

void App::poll() {
    if (!pending.valid()) { KillTimer(window, operationTimer); return; }
    if (pending.wait_for(std::chrono::seconds(0)) != std::future_status::ready) return;
    KillTimer(window, operationTimer);
    auto result = pending.get();
    session = result.session;
    if (!result.error.empty()) {
        resumeStart = false;
        controls();
        setStatus(session ? L"Сессия раздачи сохранена. Можно повторить остановку." : L"Операция не выполнена.", RGB(185, 28, 28));
        show();
        MessageBoxW(window, result.error.c_str(), L"WifiOwn", MB_ICONWARNING);
    } else if (current == Operation::Refresh) {
        sources = std::move(result.sources);
        ComboBox_ResetContent(sourceBox);
        int saved = CB_ERR;
        for (size_t i = 0; i < sources.size(); ++i) {
            ComboBox_AddString(sourceBox, sources[i].label.c_str());
            if (sources[i].id == settings.profile) saved = static_cast<int>(i);
        }
        ComboBox_SetCurSel(sourceBox, saved == CB_ERR && !sources.empty() ? 0 : saved);
        setStatus(sources.empty() ? L"Windows не нашла активных сетевых подключений." : L"Раздача выключена.");
        if (std::exchange(resumeStart, false)) {
            if (saved != CB_ERR) { begin(Operation::Start); return; }
            MessageBoxW(window, L"Сохранённое подключение недоступно.", L"WifiOwn", MB_ICONWARNING);
        }
    } else {
        setStatus(session ? L"Раздача включена" : L"Раздача выключена", session ? RGB(21, 128, 61) : muted);
        if (current == Operation::Exit) { DestroyWindow(window); return; }
    }
    controls();
}

void App::command(int id) {
    switch (id) {
    case Open: show(); break;
    case Hide:
        if (trayReady) ShowWindow(window, SW_HIDE);
        break;
    case Refresh: begin(Operation::Refresh); break;
    case Toggle: begin(session ? Operation::Stop : Operation::Start); break;
    case Stop: begin(Operation::Stop); break;
    case Exit: begin(Operation::Exit); break;
    case Reveal:
        Edit_SetPasswordChar(passwordBox,
            IsDlgButtonChecked(window, Reveal) == BST_CHECKED ? 0 : L'●');
        InvalidateRect(passwordBox, nullptr, TRUE);
        break;
    }
}

LRESULT CALLBACK windowProc(HWND window, UINT message, WPARAM wparam, LPARAM lparam) {
    if (message == WM_NCCREATE) {
        auto creation = reinterpret_cast<CREATESTRUCTW*>(lparam);
        auto app = static_cast<App*>(creation->lpCreateParams);
        app->window = window;
        SetWindowLongPtrW(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(app));
    }
    auto app = reinterpret_cast<App*>(GetWindowLongPtrW(window, GWLP_USERDATA));
    if (!app) return DefWindowProcW(window, message, wparam, lparam);
    try {
        if (message == app->showMessage) { app->show(); return 0; }
        if (message == app->explorerRestart) { app->tray(true); return 0; }
        switch (message) {
        case WM_COMMAND:
            if (HIWORD(wparam) == BN_CLICKED) app->command(LOWORD(wparam));
            return 0;
        case WM_ERASEBKGND:
            return 1;
        case WM_PAINT: {
            PAINTSTRUCT paint{};
            auto dc = BeginPaint(window, &paint);
            app->paint(dc);
            EndPaint(window, &paint);
            return 0;
        }
        case WM_CTLCOLORSTATIC:
        case WM_CTLCOLORBTN:
            return reinterpret_cast<LRESULT>(app->labelColors(reinterpret_cast<HDC>(wparam),
                                                               reinterpret_cast<HWND>(lparam)));
        case WM_DRAWITEM:
            if (wparam == Toggle) {
                app->drawButton(*reinterpret_cast<DRAWITEMSTRUCT*>(lparam));
                return TRUE;
            }
            break;
        case WM_SETTINGCHANGE:
        case WM_SYSCOLORCHANGE:
            RedrawWindow(window, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN);
            break;
        case WM_SYSCOMMAND:
            if ((wparam & 0xfff0) == SC_MINIMIZE) {
                app->command(Hide);
                if (!IsWindowVisible(window)) return 0;
            }
            break;
        case WM_CLOSE:
            app->command(Hide);
            if (IsWindowVisible(window)) app->command(Exit);
            return 0;
        case trayMessage:
            if (lparam == WM_LBUTTONUP || lparam == WM_LBUTTONDBLCLK) app->command(Open);
            if (lparam == WM_RBUTTONUP) {
                auto menu = CreatePopupMenu();
                if (!menu) return 0;
                AppendMenuW(menu, MF_STRING, Open, L"Открыть WifiOwn");
                AppendMenuW(menu, MF_STRING | (app->session ? 0 : MF_GRAYED), Stop, L"Остановить раздачу");
                AppendMenuW(menu, MF_STRING, Exit, L"Остановить и выйти");
                POINT cursor{};
                GetCursorPos(&cursor);
                SetForegroundWindow(window);
                auto selected = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON,
                                               cursor.x, cursor.y, 0, window, nullptr);
                DestroyMenu(menu);
                PostMessageW(window, WM_NULL, 0, 0);
                app->command(static_cast<int>(selected));
            }
            return 0;
        case WM_TIMER:
            if (wparam == operationTimer) app->poll();
            return 0;
        case WM_DESTROY:
            KillTimer(window, operationTimer);
            app->tray(false);
            PostQuitMessage(0);
            return 0;
        }
    } catch (...) {
        auto messageText = errorText();
        MessageBoxW(window, messageText.c_str(), L"WifiOwn", MB_ICONERROR);
        return 0;
    }
    return DefWindowProcW(window, message, wparam, lparam);
}
}

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR, int) {
    try {
        int argc{};
        auto argv = CommandLineToArgvW(GetCommandLineW(), &argc);
        winrt::check_bool(argv != nullptr);
        std::unique_ptr<void, decltype(&LocalFree)> arguments(argv, LocalFree);
        std::wstring action = argc > 1 ? argv[1] : L"";
        const bool trayOnly = action == L"--tray" && argc == 2;
        const bool handoff = argc == 3 && (action == L"--start" || action == L"--stop" ||
                                          action == L"--exit");
        if (!(argc == 1 || trayOnly || handoff)) return 2;
        if (handoff && (!administrator() || userSid() != argv[2])) {
            throw winrt::hresult_error(E_ACCESSDENIED, L"Для UAC нужна та же учётная запись Windows.");
        }
        App app;
        app.showMessage = RegisterWindowMessageW(L"WifiOwn.Desktop.Show");
        app.explorerRestart = RegisterWindowMessageW(L"TaskbarCreated");
        winrt::check_bool(app.showMessage && app.explorerRestart);
        winrt::handle mutex{CreateMutexW(nullptr, FALSE, mutexName)};
        if (!mutex && !handoff) {
            // An elevated instance may own the mutex.
            mutex.attach(OpenMutexW(SYNCHRONIZE, FALSE, mutexName));
        }
        const auto lock = mutex ? WaitForSingleObject(mutex.get(), handoff ? 15000 : 0) : WAIT_FAILED;
        if (lock != WAIT_OBJECT_0 && lock != WAIT_ABANDONED) {
            if (!handoff && !trayOnly) {
                if (auto running = FindWindowW(className, nullptr)) {
                    DWORD owner{};
                    GetWindowThreadProcessId(running, &owner);
                    AllowSetForegroundWindow(owner);
                    if (PostMessageW(running, app.showMessage, 0, 0)) return 0;
                }
            }
            if (trayOnly) return 0;
            throw winrt::hresult_error(E_FAIL, L"Закрой предыдущий экземпляр WifiOwn через меню в трее.");
        }
        // Closing the handle on process exit also releases ownership on a crash.
        app.settings = loadSettings();
        app.session = hasSession();
        app.resumeStart = action == L"--start";
        WNDCLASSW cls{};
        cls.lpfnWndProc = windowProc;
        cls.hInstance = instance;
        cls.hIcon = LoadIconW(instance, MAKEINTRESOURCEW(1));
        cls.hCursor = LoadCursorW(nullptr, IDC_ARROW);
        cls.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_BTNFACE + 1);
        cls.lpszClassName = className;
        winrt::check_bool(RegisterClassW(&cls) != 0);
        constexpr DWORD style = WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX | WS_CLIPCHILDREN;
        RECT size{0, 0, windowWidth, windowHeight};
        AdjustWindowRect(&size, style, FALSE);
        auto window = CreateWindowW(className, L"WifiOwn", style, CW_USEDEFAULT, CW_USEDEFAULT,
            size.right - size.left, size.bottom - size.top, nullptr, nullptr, instance, &app);
        winrt::check_bool(window != nullptr);
        ChangeWindowMessageFilterEx(window, app.showMessage, MSGFLT_ALLOW, nullptr);
        ChangeWindowMessageFilterEx(window, app.explorerRestart, MSGFLT_ALLOW, nullptr);
        ChangeWindowMessageFilterEx(window, trayMessage, MSGFLT_ALLOW, nullptr);
        app.initialize(instance);
        if (!trayOnly) {
            if (action == L"--stop") app.begin(Operation::Stop);
            else if (action == L"--exit") app.begin(Operation::Exit);
            app.show();
        }
        MSG message{};
        BOOL next{};
        while ((next = GetMessageW(&message, nullptr, 0, 0)) > 0) {
            if (!IsDialogMessageW(window, &message)) {
                TranslateMessage(&message);
                DispatchMessageW(&message);
            }
        }
        closeHostedNetwork();
        ReleaseMutex(mutex.get());
        return next == -1 ? 1 : static_cast<int>(message.wParam);
    } catch (...) {
        MessageBoxW(nullptr, errorText().c_str(), L"WifiOwn", MB_ICONERROR);
        return 1;
    }
}
