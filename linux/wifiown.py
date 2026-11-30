#!/usr/bin/env python3
"""WifiOwn desktop hotspot using the NetworkManager system bus."""
import os
import pwd
import secrets
import threading
import time
import uuid

import gi

gi.require_version("Gtk", "3.0")
from gi.repository import Gio, GLib, Gtk

NM = "org.freedesktop.NetworkManager"
ROOT = "/org/freedesktop/NetworkManager"
DEVICE = NM + ".Device"
ACTIVE = NM + ".Connection.Active"
PROFILE = str(uuid.uuid5(uuid.NAMESPACE_URL, f"https://github.com/H-P-Star/wifi/hotspot/{os.getuid()}"))
WIFI_TYPE = 2
AP_CAPABILITY = 0x40
DISCONNECTED = 30
ACTIVATED = 2
V = GLib.Variant


class Hotspot:
    def __init__(self):
        self.bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)

    def call(self, path, interface, method, args=None):
        return self.bus.call_sync(
            NM, path, interface, method, args, None,
            Gio.DBusCallFlags.ALLOW_INTERACTIVE_AUTHORIZATION, 30000, None,
        ).unpack()

    def properties(self, path, interface):
        return self.call(path, "org.freedesktop.DBus.Properties", "GetAll", V("(s)", (interface,)))[0]

    def connections(self):
        for path in self.properties(ROOT, NM)["ActiveConnections"]:
            yield path, self.properties(path, ACTIVE)

    def snapshot(self):
        upstream = False
        active = None
        for path, props in self.connections():
            if props["Uuid"] == PROFILE:
                active = (path, props["State"])
            if props.get("Default") and props["Uuid"] != PROFILE:
                upstream = True
        adapters = []
        for path in self.call(ROOT, NM, "GetDevices")[0]:
            info = self.properties(path, DEVICE)
            if info["DeviceType"] != WIFI_TYPE or info["State"] != DISCONNECTED:
                continue
            capabilities = self.properties(path, DEVICE + ".Wireless")["WirelessCapabilities"]
            if capabilities & AP_CAPABILITY:
                adapters.append((path, info["Interface"]))
        return active, adapters, upstream

    def start(self, device, ssid, password):
        ssid_bytes = ssid.encode()
        if not 1 <= len(ssid_bytes) <= 32 or any(ord(char) < 32 or ord(char) == 127 for char in ssid):
            raise ValueError("Имя сети должно занимать 1–32 байта UTF-8.")
        if not 8 <= len(password) <= 63 or any(not 32 <= ord(char) <= 126 for char in password):
            raise ValueError("Пароль должен содержать 8–63 печатных ASCII-символа.")
        active, adapters, upstream = self.snapshot()
        if active or device not in dict(adapters) or not upstream:
            raise RuntimeError("Нужны свободный Wi-Fi-адаптер и отдельное подключение с маршрутом IPv4.")

        config = {
            "connection": {"id": V("s", "WifiOwn"), "uuid": V("s", PROFILE),
                           "type": V("s", "802-11-wireless"), "autoconnect": V("b", False),
                           "permissions": V("as", [f"user:{pwd.getpwuid(os.getuid()).pw_name}:"])},
            "802-11-wireless": {"ssid": V("ay", list(ssid_bytes)), "mode": V("s", "ap"), "band": V("s", "bg")},
            "802-11-wireless-security": {"key-mgmt": V("s", "wpa-psk"), "proto": V("as", ["rsn"]),
                                         "psk": V("s", password)},
            "ipv4": {"method": V("s", "shared")},
            "ipv6": {"method": V("s", "disabled")},
        }
        args = V("(a{sa{sv}}ooa{sv})", (config, device, "/", {"persist": V("s", "volatile")}))
        _, path, _ = self.call(ROOT, NM, "AddAndActivateConnection2", args)
        try:
            until = time.monotonic() + 20
            while time.monotonic() < until:
                state = self.properties(path, ACTIVE)["State"]
                if state == ACTIVATED:
                    return
                if state > ACTIVATED:
                    break
                time.sleep(0.5)
            raise RuntimeError("NetworkManager не подтвердил запуск точки.")
        except Exception:
            try:
                self.call(ROOT, NM, "DeactivateConnection", V("(o)", (path,)))
            except GLib.Error:
                pass
            raise

    def stop(self):
        for path, props in self.connections():
            if props["Uuid"] == PROFILE:
                self.call(ROOT, NM, "DeactivateConnection", V("(o)", (path,)))
                return


class Window(Gtk.ApplicationWindow):
    def __init__(self, application):
        super().__init__(application=application, title="WifiOwn")
        self.set_default_size(420, 330)
        self.set_border_width(24)
        self.set_resizable(False)
        self.set_icon_name("wifiown")
        self.active = False
        self.busy = False
        self.credentials_known = False

        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12)
        self.add(box)
        header = Gtk.Box(spacing=12)
        header.pack_start(Gtk.Image.new_from_icon_name("wifiown", Gtk.IconSize.DIALOG), False, False, 0)
        title = Gtk.Label()
        title.set_markup("<span size='xx-large' weight='semibold'>WifiOwn</span>")
        header.pack_start(title, False, False, 0)
        box.pack_start(header, False, False, 0)
        self.adapters = Gtk.ComboBoxText()
        self.ssid = Gtk.Entry(text="WiFi-Own", max_length=32)
        self.password = Gtk.Entry(text=secrets.token_urlsafe(15), visibility=False, max_length=63)
        for label, field in (("Адаптер точки доступа", self.adapters), ("Имя сети", self.ssid),
                             ("Пароль Wi-Fi", self.password)):
            box.pack_start(Gtk.Label(label=label, xalign=0), False, False, 0)
            box.pack_start(field, False, False, 0)
        self.reveal = Gtk.CheckButton(label="Показать пароль")
        self.reveal.connect("toggled", lambda button: self.password.set_visibility(button.get_active()))
        box.pack_start(self.reveal, False, False, 0)

        self.status = Gtk.Label(xalign=0, wrap=True)
        box.pack_start(self.status, False, False, 0)
        actions = Gtk.ButtonBox(orientation=Gtk.Orientation.HORIZONTAL)
        actions.set_layout(Gtk.ButtonBoxStyle.END)
        actions.set_spacing(8)
        self.refresh = Gtk.Button(label="Обновить")
        self.toggle = Gtk.Button(label="Включить раздачу")
        self.toggle.get_style_context().add_class("suggested-action")
        actions.add(self.refresh)
        actions.add(self.toggle)
        box.pack_start(actions, False, False, 0)
        self.toggle.connect("clicked", self.toggle_hotspot)
        self.refresh.connect("clicked", lambda _: self.run())
        self.connect("delete-event", lambda *_: self.busy)
        self.run()

    def toggle_hotspot(self, _):
        if self.active:
            self.run(lambda hotspot: hotspot.stop())
        else:
            device = self.adapters.get_active_id()
            ssid, password = self.ssid.get_text(), self.password.get_text()
            self.credentials_known = True
            self.run(lambda hotspot: hotspot.start(device, ssid, password))

    def run(self, action=None):
        if self.busy:
            return
        self.busy = True
        self.toggle.set_sensitive(False)
        self.refresh.set_sensitive(False)
        self.status.set_text("Обновление состояния…")

        def worker():
            result, error = None, None
            try:
                hotspot = Hotspot()
                if action:
                    try:
                        action(hotspot)
                    except (GLib.Error, ValueError, RuntimeError) as problem:
                        error = str(problem)
                result = hotspot.snapshot()
            except (GLib.Error, ValueError, RuntimeError) as problem:
                error = error or str(problem)
            GLib.idle_add(self.update, result, error)

        threading.Thread(target=worker, daemon=True).start()

    def update(self, result, error):
        upstream = False
        self.adapters.remove_all()
        if result:
            active, devices, upstream = result
            self.active = bool(active)
            if self.active and not self.credentials_known:
                self.ssid.set_text("")
                self.password.set_text("")
            elif not self.active and not self.ssid.get_text():
                self.ssid.set_text("WiFi-Own")
                self.password.set_text(secrets.token_urlsafe(15))
            for path, name in devices:
                self.adapters.append(path, name)
            if devices:
                self.adapters.set_active(0)
            if active:
                message = "Раздача включена" if active[1] == ACTIVATED else "Состояние точки меняется"
            elif not devices:
                message = "Нет свободного адаптера с поддержкой точки доступа."
            elif not upstream:
                message = "Подключи интернет через отдельный интерфейс."
            else:
                message = "Раздача выключена"
        else:
            message = "NetworkManager недоступен."
        self.status.set_text(error or message)
        for control in (self.adapters, self.ssid, self.password):
            control.set_sensitive(not self.active)
        self.reveal.set_sensitive(not self.active or self.credentials_known)
        self.toggle.set_label("Остановить раздачу" if self.active else "Включить раздачу")
        self.toggle.set_sensitive(bool(result) and (self.active or
                                  (upstream and self.adapters.get_active_id() is not None)))
        self.refresh.set_sensitive(True)
        self.busy = False
        return GLib.SOURCE_REMOVE


def main():
    app = Gtk.Application(application_id="io.github.hpstar.WifiOwn")

    def activate(application):
        window = application.get_active_window() or Window(application)
        window.show_all()
        window.present()

    app.connect("activate", activate)
    return app.run(None)


if __name__ == "__main__":
    raise SystemExit(main())
