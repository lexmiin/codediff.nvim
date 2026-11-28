{
  description = "codediff.nvim development environment";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = {
    nixpkgs,
    flake-utils,
    ...
  }:
    flake-utils.lib.eachDefaultSystem (
      system: let
        pkgs = nixpkgs.legacyPackages.${system};
      in {
        formatter = pkgs.alejandra;

        devShells.default = pkgs.mkShell {
          packages = [
            # Native library build (make build / make test-c)
            pkgs.cmake
            pkgs.gnumake
            pkgs.llvmPackages.openmp

            # Lua formatting and diagnostics (make lint / make format)
            pkgs.stylua
            pkgs.lua-language-server

            # Regression check against VSCode's diff (scripts/test_diff_comparison.sh)
            pkgs.nodejs

            # scripts/find_orphan_comments.py (stdlib only)
            pkgs.python3
          ];
        };
      }
    );
}
