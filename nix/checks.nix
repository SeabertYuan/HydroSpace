# Cheap evaluation tests of the Home Manager module (`nix flake check`). They don't need Home Manager: the few Home
# Manager options that the module uses are stubbed
{ pkgs, hmModule }:
let
  inherit (pkgs) lib;

  # `generate` returns the attrs instead of a file: reading a generated file would be import-from-derivation, and the
  # checks run on Linux without building anything
  pkgsForTests = pkgs // {
    formats = pkgs.formats // {
      toml = args: pkgs.formats.toml args // { generate = _name: value: value; };
    };
  };

  stubPackage = pkgs.runCommand "hydrospace-stub" { meta.mainProgram = "hydrospace"; } "mkdir $out";

  hmStub =
    { config, ... }:
    {
      options = {
        assertions = lib.mkOption {
          type = lib.types.listOf lib.types.unspecified;
          default = [ ];
        };
        home.packages = lib.mkOption {
          type = lib.types.listOf lib.types.package;
          default = [ ];
        };
        home.file = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule (
              { name, ... }:
              {
                freeformType = lib.types.attrsOf lib.types.anything;
                options.enable = lib.mkOption { default = true; };
                options.target = lib.mkOption { default = name; };
              }
            )
          );
          default = { };
        };
        home.homeDirectory = lib.mkOption { default = "/Users/alice"; };
        home.username = lib.mkOption { default = "alice"; };
        home.profileDirectory = lib.mkOption { default = "/Users/alice/.nix-profile"; };
        xdg.configHome = lib.mkOption { default = "${config.home.homeDirectory}/.config"; };
        xdg.configFile = lib.mkOption {
          type = lib.types.attrsOf (lib.types.attrsOf lib.types.anything);
          default = { };
        };
        launchd.agents = lib.mkOption {
          type = lib.types.attrsOf (lib.types.attrsOf lib.types.anything);
          default = { };
        };
      };
    };

  eval =
    hydrospace:
    (lib.evalModules {
      modules = [
        hmStub
        hmModule
        { _module.args.pkgs = pkgsForTests; }
        {
          programs.hydrospace = {
            enable = true;
            package = lib.mkDefault stubPackage;
          }
          // hydrospace;
        }
      ];
    }).config;

  failedAssertions = config: map (a: a.message) (lib.filter (a: !a.assertion) config.assertions);
  configFile = config: config.xdg.configFile."hydrospace/hydrospace.toml" or null;
  agent = config: config.launchd.agents.hydrospace.config or null;

  default = eval { };
  launchd = eval { launchd.enable = true; };
  noKeepAlive = eval {
    launchd.enable = true;
    launchd.keepAlive = false;
  };
  settings = eval {
    launchd.enable = true;
    settings = {
      start-at-login = true;
      gaps.inner.horizontal = 8;
    };
  };
  startAtLoginWithoutLaunchd = eval { settings.start-at-login = true; };
  settingsOnly = eval { settings.gaps.inner.horizontal = 8; };
  dotfileConflict =
    (lib.evalModules {
      modules = [
        hmStub
        hmModule
        { _module.args.pkgs = pkgsForTests; }
        {
          programs.hydrospace = {
            enable = true;
            package = stubPackage;
            settings.gaps.inner.horizontal = 8;
          };
          home.file.".hydrospace.toml".text = "";
        }
      ];
    }).config;

  tests = {
    defaultInstallsOnlyThePackage =
      failedAssertions default == [ ]
      && default.home.packages == [ stubPackage ]
      && configFile default == null
      && agent default == null;
    launchdAgent =
      failedAssertions launchd == [ ]
      && (agent launchd).Program == "${stubPackage}/Applications/HydroSpace.app/Contents/MacOS/HydroSpace"
      && (agent launchd).KeepAlive == { SuccessfulExit = false; }
      && (agent launchd).EnvironmentVariables.HYDROSPACE_LAUNCHD == "1"
      && lib.hasPrefix "/Users/alice/.nix-profile/bin:" (agent launchd).EnvironmentVariables.PATH;
    noKeepAlive = (agent noKeepAlive).KeepAlive == false;
    settingsWriteTheConfigFile =
      failedAssertions settings == [ ]
      && (configFile settings).source.start-at-login == false
      && (configFile settings).source.gaps.inner.horizontal == 8;
    startAtLoginWithoutLaunchdFails = lib.length (failedAssertions startAtLoginWithoutLaunchd) == 1;
    settingsWithoutDotfileIsOk =
      failedAssertions settingsOnly == [ ] && configFile settingsOnly != null;
    settingsAndDotfileFail = lib.length (failedAssertions dotfileConflict) == 1;
    nullPackageWithLaunchdFails =
      lib.length (
        failedAssertions (eval {
          package = null;
          launchd.enable = true;
        })
      ) == 1;
  };

  failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) tests);
in
{
  hm-module =
    if failed == [ ] then
      pkgs.runCommand "hydrospace-hm-module-tests" { } "touch $out"
    else
      throw "HydroSpace Home Manager module tests failed: ${lib.concatStringsSep ", " failed}";
}
