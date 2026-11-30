{ pkgs ? import <nixpkgs> {} }:
let
  python = pkgs.python3.withPackages (ps: [ ps.pygobject3 ]);
in
pkgs.stdenvNoCC.mkDerivation {
  pname = "wifiown";
  version = pkgs.lib.trim (builtins.readFile ./VERSION);
  src = pkgs.lib.cleanSourceWith {
    src = ./.;
    filter = path: _: path == toString ./.
      || pkgs.lib.hasPrefix (toString ./linux) path
      || pkgs.lib.hasPrefix (toString ./brand) path
      || pkgs.lib.hasPrefix (toString ./packaging) path;
  };
  nativeBuildInputs = [ pkgs.wrapGAppsHook3 pkgs.gobject-introspection pkgs.makeWrapper ];
  buildInputs = [ pkgs.gtk3 ];
  dontWrapGApps = true;
  installPhase = ''
    runHook preInstall
    bash packaging/install-linux.sh "" "$out"
    rm "$out/bin/wifiown"
    install -Dm644 linux/wifiown.py "$out/libexec/wifiown.py"
    runHook postInstall
  '';
  postFixup = ''
    makeWrapper ${python}/bin/python "$out/bin/wifiown" \
      --add-flags "$out/libexec/wifiown.py" \
      "''${gappsWrapperArgs[@]}"
  '';
  meta.platforms = pkgs.lib.platforms.linux;
}
