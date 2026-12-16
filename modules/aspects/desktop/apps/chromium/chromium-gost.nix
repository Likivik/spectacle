{ den, lib, ... }: let
  cfg = "chromium-gost";
in {
  den.aspects.${cfg} = {
    nixos = { pkgs, ... }: let
      chromiumGost = pkgs.callPackage ../../../../../pkgs/chromium-gost { };
    in {
      environment.systemPackages = [ chromiumGost ];

      environment.sessionVariables = {
        CHROME_GOST = "chromium-gost";
      };

      environment.etc."chromium/policies/managed/policy.json".text = ''
        {
          "policies": {
            "BackgroundModeEnabled": true,
            "AutoFillEnabled": false,
            "PasswordManagerEnabled": false,
            "ExtensionInstallForcelist": [
              "pbcgcpeifkdjijdjambaakmhhpkfgoec;https://clients2.google.com/service/update2/crx",
              "hnhppcgejeffnbnioloohhmndpmclaga;https://clients2.google.com/service/update2/crx",
              "nejicfcnfnecdilmajlppdcgbjilgeec;https://clients2.google.com/service/update2/crx",
              "akpjpngckapnibajopggmfhnchfpnkkf;https://clients2.google.com/service/update2/crx",
              "momffihklfhkoakghidmkdocdkbfmoac;https://clients2.google.com/service/update2/crx",
              "kbeplgmhdbgnbpfkcmndbhjfadkhinhn;https://clients2.google.com/service/update2/crx",
              "nhbmmgegnhdhkcclaandbaipceebnckc;https://clients2.google.com/service/update2/crx"
            ]
          }
        }
      '';

      environment.etc."chromium/extensions/pbcgcpeifkdjijdjambaakmhhpkfgoec.json".source =
        pkgs.writeText "pbcgcpeifkdjijdjambaakmhhpkfgoec.json" (builtins.toJSON {
          external_crx = "${chromiumGost}/opt/chromium-gost/default_apps/pbcgcpeifkdjijdjambaakmhhpkfgoec-26.6100.8.crx";
          external_version = "26.6100.8";
          external_update_url = "https://clients2.google.com/service/update2/crx";
        });

      # CryptoPro CAdES Browser Plugin. Bundled in the package and registered as
      # a system-level external extension, so a fresh profile has it without a
      # manual install; the legacy 1.2.13 CRX is no longer on the Web Store.
      environment.etc."chromium/extensions/pfhgbfnnjiafkhfdkmpiflachepdcjod.json".source =
        pkgs.writeText "pfhgbfnnjiafkhfdkmpiflachepdcjod.json" (builtins.toJSON {
          external_crx = "${chromiumGost}/opt/chromium-gost/default_apps/pfhgbfnnjiafkhfdkmpiflachepdcjod-1.3.17.crx";
          external_version = "1.3.17";
          external_update_url = "https://clients2.google.com/service/update2/crx";
        });
    };
  };
}
