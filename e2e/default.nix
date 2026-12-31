{
  pkgs,
  genovese,
}:
{
  abseil-cpp = import ./abseil-cpp { inherit pkgs genovese; };
  bazel = import ./bazel { inherit pkgs genovese; };
  bazel-skylib = import ./bazel-skylib { inherit pkgs genovese; };
  boringssl = import ./boringssl { inherit pkgs genovese; };
  buildbarn = import ./buildbarn { inherit pkgs genovese; };
  buildbuddy = import ./buildbuddy { inherit pkgs genovese; };
  crubit = import ./crubit { inherit pkgs genovese; };
  dagger = import ./dagger { inherit pkgs genovese; };
  distroless = import ./distroless { inherit pkgs genovese; };
  gerrit = import ./gerrit { inherit pkgs genovese; };
  gvisor = import ./gvisor { inherit pkgs genovese; };
  jsonnet = import ./jsonnet { inherit pkgs genovese; };
  openxla = import ./openxla { inherit pkgs genovese; };
  protobuf = import ./protobuf { inherit pkgs genovese; };
  quiche = import ./quiche { inherit pkgs genovese; };
  re2 = import ./re2 { inherit pkgs genovese; };
  selenium = import ./selenium { inherit pkgs genovese; };
  zml = import ./zml { inherit pkgs genovese; };
}
