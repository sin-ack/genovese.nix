{
  pkgs,
  genovese,
}:
{
  abseil-cpp = import ./abseil-cpp { inherit pkgs genovese; };
  bazel = import ./bazel { inherit pkgs genovese; };
  bazel-skylib = import ./bazel-skylib { inherit pkgs genovese; };
  boringssl = import ./boringssl { inherit pkgs genovese; };
  jsonnet = import ./jsonnet { inherit pkgs genovese; };
  protobuf = import ./protobuf { inherit pkgs genovese; };
  quiche = import ./quiche { inherit pkgs genovese; };
  re2 = import ./re2 { inherit pkgs genovese; };
}
