{
  description = "heimdash — NixOS home-server dashboard (Zig + Datastar)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    flake-parts.url = "github:hercules-ci/flake-parts";
    flake-parts.inputs.nixpkgs-lib.follows = "nixpkgs";

    treefmt-nix.url = "github:numtide/treefmt-nix";
    treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    inputs@{ self, flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];

      imports = [ inputs.treefmt-nix.flakeModule ];

      perSystem =
        {
          config,
          pkgs,
          ...
        }:
        let
          inherit (pkgs) lib zig zls;
          linuxOnly = lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux;
        in
        {
          packages = linuxOnly {
            default = pkgs.stdenvNoCC.mkDerivation {
              name = "heimdash";
              src = lib.fileset.toSource {
                root = ./.;
                fileset = lib.fileset.unions [
                  ./assets
                  ./src
                  ./build.zig
                  ./build.zig.zon
                ];
              };

              nativeBuildInputs = [ zig ];
              dontBuild = true;
              doCheck = true;
              dontPatchELF = true;

              meta = {
                description = "NixOS home-server dashboard (Zig + Datastar)";
                homepage = "https://github.com/reuski/heimdash";
                license = lib.licenses.agpl3Only;
                mainProgram = "heimdash";
                platforms = lib.platforms.linux;
              };
            };
          };

          checks = linuxOnly {
            unit-tests = config.packages.default;
          };

          apps = linuxOnly {
            default = {
              type = "app";
              program = lib.getExe config.packages.default;
              meta.description = config.packages.default.meta.description;
            };
          };

          devShells.default = pkgs.mkShellNoCC {
            packages = [
              zig
              zls
              pkgs.nixd
              config.treefmt.build.wrapper
            ]
            ++ (builtins.attrValues config.treefmt.build.programs);
          };

          treefmt = {
            projectRootFile = "flake.nix";

            programs.nixfmt.enable = true;
            programs.prettier.enable = true;

            settings.formatter = {
              zig-fmt = {
                command = "${zig}/bin/zig";
                options = [ "fmt" ];
                includes = [
                  "*.zig"
                  "*.zon"
                ];
              };
              prettier = {
                includes = [
                  "*.html"
                  "*.css"
                  "*.md"
                  "*.yml"
                  "*.yaml"
                  "*.json"
                ];
                excludes = [
                  "assets/datastar.js"
                  "LICENSE"
                  "flake.lock"
                ];
              };
            };
          };
        };

      flake.nixosModules.default = import ./module.nix self;
    };
}
