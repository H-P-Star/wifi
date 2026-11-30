%{!?wifiown_version:%{error:Set wifiown_version from VERSION}}
Name: wifiown
Version: %{wifiown_version}
Release: 1
Summary: Wi-Fi hotspot desktop app powered by NetworkManager
License: LicenseRef-Unspecified
URL: https://github.com/H-P-Star/wifi
Source0: wifiown-%{version}.tar.gz
BuildArch: noarch
%if 0%{?wifiown_opensuse}
Requires: python3
Requires: python3-gobject
Requires: typelib-1_0-Gtk-3_0
%else
Requires: python3
Requires: python3-gobject
Requires: gtk3
%endif
Requires: NetworkManager
Requires: dnsmasq

%description
WifiOwn starts and stops a WPA2 access point on a dedicated adapter.

%prep
%setup -q

%install
bash packaging/install-linux.sh "%{buildroot}" "%{_prefix}"

%files
%{_bindir}/wifiown
%{_datadir}/applications/io.github.hpstar.WifiOwn.desktop
%{_datadir}/icons/hicolor/scalable/apps/wifiown.svg
