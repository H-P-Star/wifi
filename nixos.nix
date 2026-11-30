{ config, lib, pkgs, ... }:
let
  cfg = config.programs.wifiown;
in {
  options.programs.wifiown = {
    enable = lib.mkEnableOption "WifiOwn Wi-Fi hotspot";
    hotspotInterface = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "wlan1";
      description = "Dedicated AP interface on which to allow DHCP and DNS.";
    };
  };
  config = lib.mkIf cfg.enable {
    networking.networkmanager.enable = true;
    environment.systemPackages = [ (import ./default.nix { inherit pkgs; }) ];
    networking.firewall.interfaces = lib.optionalAttrs (cfg.hotspotInterface != null) {
      ${cfg.hotspotInterface} = {
        allowedUDPPorts = [ 53 67 ];
        allowedTCPPorts = [ 53 ];
      };
    };
  };
}
