# Установка WifiOwn 3.2

| Система | Пакет | Установка |
|---|---|---|
| Windows 11 x64 | `WifiOwn-Setup-x64.exe` | Запустить установщик и открыть WifiOwn из меню «Пуск» |
| Debian, Ubuntu, Linux Mint, Pop!_OS | `wifiown_3.2.0_all.deb` | `sudo apt install ./wifiown_3.2.0_all.deb` |
| Fedora | `wifiown-3.2.0-fedora.noarch.rpm` | `sudo dnf install ./wifiown-3.2.0-fedora.noarch.rpm` |
| openSUSE Tumbleweed | `wifiown-3.2.0-opensuse.noarch.rpm` | `sudo zypper install ./wifiown-3.2.0-opensuse.noarch.rpm` |
| Arch Linux, EndeavourOS, Manjaro | `wifiown-3.2.0-1-any.pkg.tar.zst` | `sudo pacman -U ./wifiown-3.2.0-1-any.pkg.tar.zst` |
| NixOS | `WifiOwn-3.2.0-nixos.tar.gz` | Подключить модуль конфигурации |
| macOS 12 и новее, Intel и Apple Silicon | `WifiOwn-3.2.0-macos-universal.pkg` | Установить пакет и открыть WifiOwn из «Программ» |

## Linux

Приложение запускается из меню приложений или командой `wifiown`.
Нужны запущенный NetworkManager, графическая сессия с авторизацией PolicyKit,
свободный Wi-Fi-адаптер с поддержкой AP и отдельное подключение IPv4,
которое NetworkManager видит как маршрут по умолчанию. WifiOwn использует
режим `shared` для DHCP и NAT и включает WPA2 на 2,4 ГГц. NetworkManager
разрешает операции согласно системной политике. Автозапуска точки нет.
Закрытие окна оставляет активную точку в NetworkManager. Для отключения
открой WifiOwn и нажми «Остановить раздачу».

Если на машине работает предыдущая точка на hostapd, сначала останови её штатной
командой `sudo wifi-share stop`. [Инструкции для старой версии](README.md#управление)

## NixOS

Распакуй архив в каталог конфигурации. Добавь модуль в `imports` и включи
опцию. При использовании flakes файлы модуля должны входить в дерево конфигурации.

```nix
{
  imports = [ ./WifiOwn/nixos.nix ];
  programs.wifiown.enable = true;
  programs.wifiown.hotspotInterface = "wlan1";
  users.users.alice.extraGroups = [ "networkmanager" ];
}
```

Подставь имя своего пользователя и отдельного AP-интерфейса, выполни обычный `sudo nixos-rebuild switch`
и перелогинься, если изменилось членство в группе. Модуль включает NetworkManager.
Опция `hotspotInterface` разрешает DHCP и DNS в брандмауэре на выбранном
интерфейсе. Оставь её пустой, если эти правила уже заданы отдельно.
Если интерфейсы сейчас управляются другим сетевым сервисом, сначала определи,
каким интерфейсам следует перейти под управление NetworkManager.
[Руководство NixOS по NetworkManager](https://wiki.nixos.org/wiki/NetworkManager)

## macOS

WifiOwn открывает системный экран общего доступа. На Monterey выбери
**«Системные настройки → Общий доступ → Общий интернет»**, укажи **Ethernet**
как источник и **Wi-Fi** для подключаемых устройств. Задай имя и пароль в
«Настройках Wi-Fi», затем включи «Общий интернет». Радио и раздачей управляет
macOS. Чтобы удалить вспомогательное приложение, перемести WifiOwn из
«Программ» в Корзину.
[Руководство Apple по общему доступу](https://support.apple.com/guide/mac-help/mchlp1540/mac)

## Выпуск через GitHub Actions

1. Закоммить изменения в GitHub. На вкладке **Actions** вручную запусти
   **WifiOwn release packages** и скачай пакеты из **Artifacts**. Этот запуск
   предназначен для тестирования.
2. Проверь на целевых системах установку, запуск, остановку раздачи и удаление.
   На Linux и Windows подключи к точке отдельное устройство и проверь доступ
   к сайту. На Mac с Monterey Intel проверь запуск приложения и открытие
   «Общего доступа». Если проект будет распространяться публично, укажи
   условия лицензии и обнови метаданные пакетов.
3. Создай тег на проверенном коммите. Имя тега должно совпадать с файлом
   `VERSION` с префиксом `v`.

   ```bash
   git tag -a v3.2.0 -m 'WifiOwn 3.2.0'
   git push origin v3.2.0
   ```

4. После успешной сборки всех пакетов workflow создаст **черновик** в
   **Releases** с установщиками, исходниками и `SHA256SUMS.txt`.
   Просмотри описание и файлы, затем нажми **Publish release**.
   Если ещё идёт тестирование, отметь **pre-release**.
   [Управление релизами GitHub](https://docs.github.com/en/repositories/releasing-projects-on-github/managing-releases-in-a-repository)

Для выпуска macOS вне App Store собери пакет с сертификатами **Developer ID
Application** и **Developer ID Installer**. Сборка GitHub без сертификатов
выпускает тестовый пакет. Для публичного выпуска замени именной файл в
черновике подписанным и нотариализованным пакетом, затем обнови его строку в
`SHA256SUMS.txt`. Сертификаты и ключи хранятся вне репозитория.

```bash
export WIFIOWN_MAC_APP_IDENTITY='Developer ID Application: …'
export WIFIOWN_MAC_INSTALLER_IDENTITY='Developer ID Installer: …'
bash macos/build.sh
xcrun notarytool submit dist/WifiOwn-3.2.0-macos-universal.pkg --keychain-profile WifiOwn --wait
xcrun stapler staple dist/WifiOwn-3.2.0-macos-universal.pkg
xcrun stapler validate dist/WifiOwn-3.2.0-macos-universal.pkg
shasum -a 256 dist/WifiOwn-3.2.0-macos-universal.pkg
```

`WifiOwn` в команде `notarytool` — имя заранее созданного профиля учётных
данных в Keychain. Windows-установщик в CI также собирается без подписи.
[Руководство Apple по нотариализации](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
