{ inputs, den, ... }:
{
  den.aspects.desktop.common-extra.gaming = {
    nixos =
      { config, pkgs, ... }:
      {
        # 32-bit userspace for Wine/Proton games.
        hardware.graphics.enable32Bit = true;

        programs.gamemode = {
          enable = true;
          settings.general.inhibit_screensaver = 0;
        };
        programs.gamescope = {
          enable = true;
          capSysNice = true;
          enableWsi = true;
          env.ENABLE_GAMESCOPE_WSI = "1";
          args = [ "--rt" ];
        };

        environment.sessionVariables.MANGOHUD = "1";

        environment.systemPackages = with pkgs; [
          (bottles.override { removeWarningPopup = true; })
          mangohud
        ];
      };
  };
}