{ lib }:
{
  rules_go = import ./rules_go.nix { inherit lib; };
  rules_js = import ./rules_js.nix { inherit lib; };
  rules_rs = import ./rules_rs.nix { inherit lib; };
  rules_rust = import ./rules_rust.nix { inherit lib; };
}
