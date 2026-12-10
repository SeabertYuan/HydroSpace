# Home Manager module: programs.hydrospace. See dev-docs/hydrospace-nix-release.md
# Usable with and without flakes: it only needs ./package.nix
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkIf mkOption types;
  cfg = config.programs.hydrospace;
  tomlFormat = pkgs.formats.toml { };
  configFile = "hydrospace/hydrospace.toml";
  startAtLogin = cfg.settings."start-at-login" or false;
  hmManagedDotfile = lib.any (file: file.enable && file.target == ".hydrospace.toml") (
    lib.attrValues config.home.file
  );
in
{
  options.programs.hydrospace = {
    enable = lib.mkEnableOption "HydroSpace, an i3-like tiling window manager for macOS (a fork of AeroSpace)";

    package = mkOption {
      type = types.nullOr types.package;
      default = pkgs.callPackage ./package.nix { };
      defaultText = lib.literalMD "HydroSpace from the latest release (`nix/package.nix`)";
      description = "The HydroSpace package. `null` doesn't install anything (then `launchd.enable` can't be used).";
    };

    settings = mkOption {
      inherit (tomlFormat) type;
      default = { };
      example = lib.literalExpression ''
        {
          gaps.inner.horizontal = 8;
          mode.main.binding = {
            alt-h = "focus left";
            alt-a = "focus parent";
          };
        }
      '';
      description = ''
        HydroSpace configuration, written to {file}`$XDG_CONFIG_HOME/${configFile}`.
        The default (`{ }`) writes nothing: HydroSpace keeps using the hand-written {file}`~/.hydrospace.toml`,
        {file}`~/.config/hydrospace/hydrospace.toml` and the legacy {file}`~/.aerospace.toml`.

        If it's not empty, don't create {file}`~/.hydrospace.toml` (HydroSpace refuses two `hydrospace` config
        files) and don't write {file}`~/.config/hydrospace/hydrospace.toml` with `home.file`/`xdg.configFile`
        yourself (Home Manager reports conflicting definitions). A legacy {file}`~/.aerospace.toml` is still merged
        underneath.
      '';
    };

    launchd = {
      enable = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Start HydroSpace at login with a launchd agent (`org.nix-community.home.hydrospace`).
          Use this instead of `start-at-login = true` in the HydroSpace config: a login item would point to a Nix
          store path, so HydroSpace ignores `start-at-login` when it's installed by Nix.
          Logs: {file}`~/Library/Logs/hydrospace.{out,err}.log`.
        '';
      };
      keepAlive = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Restart HydroSpace when it crashes. Quitting it from the menu bar (exit code 0) doesn't restart it.
        '';
      };
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = pkgs.stdenv.hostPlatform.isDarwin;
        message = "programs.hydrospace: HydroSpace only runs on macOS";
      }
      {
        assertion = !startAtLogin || cfg.launchd.enable;
        message = ''
          programs.hydrospace.settings."start-at-login" = true is ignored when HydroSpace is installed by Nix (the
          login item would point to a Nix store path). Set programs.hydrospace.launchd.enable = true instead.
        '';
      }
      {
        assertion = !cfg.launchd.enable || cfg.package != null;
        message = "programs.hydrospace.launchd.enable requires programs.hydrospace.package";
      }
      {
        assertion = cfg.settings == { } || !hmManagedDotfile;
        message = ''
          programs.hydrospace.settings writes ~/.config/${configFile}, but home.file also manages
          ~/.hydrospace.toml. HydroSpace refuses to start with both. Remove one of them.
        '';
      }
    ];

    home.packages = mkIf (cfg.package != null) [ cfg.package ];

    xdg.configFile.${configFile} = mkIf (cfg.settings != { }) {
      source = tomlFormat.generate "hydrospace.toml" (
        cfg.settings
        # start-at-login is handled by the launchd agent (see the assertion above)
        // lib.optionalAttrs (cfg.settings ? "start-at-login") { start-at-login = false; }
      );
      onChange = mkIf (cfg.package != null) ''
        if ${lib.getExe cfg.package} list-modes --current > /dev/null 2>&1; then
          ${lib.getExe cfg.package} reload-config
        fi
      '';
    };

    launchd.agents.hydrospace = mkIf cfg.launchd.enable {
      enable = true;
      config = {
        Program = "${cfg.package}/Applications/HydroSpace.app/Contents/MacOS/HydroSpace";
        RunAtLoad = true;
        KeepAlive = if cfg.launchd.keepAlive then { SuccessfulExit = false; } else false;
        ProcessType = "Interactive";
        StandardOutPath = "${config.home.homeDirectory}/Library/Logs/hydrospace.out.log";
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/hydrospace.err.log";
        EnvironmentVariables = {
          # HydroSpace ignores start-at-login when it's set
          HYDROSPACE_LAUNCHD = "1";
          XDG_CONFIG_HOME = config.xdg.configHome;
          # launchd's default PATH is /usr/bin:/bin:/usr/sbin:/sbin. exec-and-forget and the exec-* callbacks
          # inherit it (exec.inherit-env-vars), so add the Nix profiles and Homebrew
          PATH = lib.concatStringsSep ":" [
            "${config.home.profileDirectory}/bin"
            "/etc/profiles/per-user/${config.home.username}/bin"
            "/run/current-system/sw/bin"
            "/nix/var/nix/profiles/default/bin"
            "/opt/homebrew/bin"
            "/usr/local/bin"
            "/usr/bin"
            "/bin"
            "/usr/sbin"
            "/sbin"
          ];
        };
      };
    };
  };
}
