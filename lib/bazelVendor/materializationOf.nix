{
  lib,
  builtinMaterializers,
  labelToLocalPath,
}:
let
  # Fetch a URL (or list of mirror URLs), resolving workspace-local `file://`
  # URLs from `${src}` instead of passing them through to `pkgs.fetchurl`.
  #
  # This is necessary because during analysis, %workspace% placeholders in
  # paths are resolved to /build/source under the Nix build sandbox (which may
  # not necessarily contain the source tree in all derivations).
  mkFetchRepoUrl =
    {
      pkgs,
      src,
    }:
    {
      url ? null,
      urls ? lib.optional (url != null) url,
      hash,
    }:
    let
      fileMatches = lib.concatMap (
        u:
        let
          m = builtins.match "file:///+build/source/(.*)" u;
        in
        if m != null then [ (builtins.head m) ] else [ ]
      ) urls;
    in
    if fileMatches != [ ] then
      "${src}/${builtins.head fileMatches}"
    else
      pkgs.fetchurl {
        inherit urls hash;
      };
in
{
  pkgs,
  src,
  repository,
  materializers,
}:
let
  ruleName = repository.repoRuleName or "";
  rawRuleLabel = repository.repoRuleBzlLabel or "";
  ruleLabel = if lib.hasPrefix "//" rawRuleLabel then "@@${rawRuleLabel}" else rawRuleLabel;
  inherit (repository) canonicalName;

  getRepoAttr = attr: lib.findFirst (a: a.name == attr) null (repository.attribute or [ ]);
  getStringAttr =
    attr:
    let
      a = getRepoAttr attr;
    in
    if a != null then (a.stringValue or "") else "";
  getIntAttr =
    attr: default:
    let
      a = getRepoAttr attr;
    in
    if a != null && a ? intValue then a.intValue else default;
  getBoolAttr =
    attr: default:
    let
      a = getRepoAttr attr;
    in
    if a != null && a ? booleanValue then a.booleanValue else default;
  getStringListAttr =
    attr:
    let
      a = getRepoAttr attr;
    in
    if a != null then (a.stringListValue or [ ]) else [ ];
  getStringDictEntries =
    attr:
    let
      a = getRepoAttr attr;
    in
    if a != null then (a.stringDictValue or [ ]) else [ ];
  getStringListDictEntries =
    attr:
    let
      a = getRepoAttr attr;
    in
    if a != null then (a.stringListDictValue or [ ]) else [ ];
  getLabelDictEntries =
    attr:
    let
      a = getRepoAttr attr;
    in
    if a != null then (a.labelDictUnaryValue or [ ]) else [ ];

  allMaterializers = [
    builtinMaterializers.httpArchive
    builtinMaterializers.httpFile
    builtinMaterializers.httpJar
    builtinMaterializers.gitRepository
  ]
  ++ lib.flatten materializers;

  matchingMaterializer = lib.findFirst (
    materializer:
    lib.any (matcher: matcher.label == ruleLabel && matcher.rule == ruleName) materializer.matchers
  ) null allMaterializers;
in
if matchingMaterializer != null then
  (matchingMaterializer.materialize {
    inherit pkgs src canonicalName;
    fetchurl = mkFetchRepoUrl { inherit pkgs src; };

    inherit
      getBoolAttr
      getIntAttr
      getStringAttr
      getStringListAttr
      getStringDictEntries
      getStringListDictEntries
      getLabelDictEntries
      labelToLocalPath
      ;
  })
else
  {
    needsBazelVendor = true;
    repositoryContents = null;
    repositoryCacheFiles = [ ];
  }
