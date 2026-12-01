{
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixpkgs-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
    treefmt-nix.url = "github:numtide/treefmt-nix";
  };

  outputs =
    inputs@{
      self,
      nixpkgs,
      flake-parts,
      treefmt-nix,
    }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [
        treefmt-nix.flakeModule
      ];
      systems = [
        "x86_64-linux"
        "aarch64-darwin"
      ];
      perSystem =
        { pkgs, ... }:
        {
          treefmt = {
            projectRootFile = "flake.nix";
            programs = {
              nixfmt.enable = true;
              stylua.enable = true;
            };
          };
          checks.test = pkgs.runCommand "claude-code-kugutsu-test" { nativeBuildInputs = [ pkgs.lua5_4 ]; } ''
            cd ${self}
            lua tests/run.lua
            touch $out
          '';
          devShells = {
            default = pkgs.mkShell {
              packages = with pkgs; [
                lua5_4
                stylua
              ];
              shellHook = ''
                export KUGUTSU_CONFIG="$PWD/init.lua"
              '';
            };
          };
        };
    };
}
