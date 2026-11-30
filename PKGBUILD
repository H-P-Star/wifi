pkgname=wifiown
pkgver=3.2.0
pkgrel=1
pkgdesc='Wi-Fi hotspot desktop app powered by NetworkManager'
arch=('any')
url='https://github.com/H-P-Star/wifi'
license=('custom')
depends=('python' 'python-gobject' 'gtk3' 'networkmanager' 'dnsmasq')

package() {
    bash "$startdir/packaging/install-linux.sh" "$pkgdir"
}
