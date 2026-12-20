//! Parser for the unstable `bazel dump` format to extract repo definition
//! specs.
//!
//! Unlike `bazel mod show_repo @@repo...`, which indiscriminately evaluates
//! every module extension in MODULE.bazel, the `bazel dump` output only gives
//! us what's in the analysis cache, which are the only ones relevant for the
//! targets we've requested.
//!
//! FIXME: The `bazel dump` interface is unstable and should not be used like
//!        this.  Nuke this module by making it so that Bazel avoids evaluating
//!        BazelModuleInspectorValue.KEY when a specific repo is requested
//!        from `bazel mod show_repo`.

use serde::Serialize;
use starlark_syntax::{
    codemap::Spanned,
    lexer::TokenInt,
    syntax::{
        AstModule, Dialect, DialectTypes,
        ast::{ArgumentP, AstLiteral, AstNoPayload, ExprP, IdentP, StmtP},
    },
};

static STARLARK_LITERAL_DIALECT: Dialect = Dialect {
    enable_def: false,
    enable_lambda: false,
    enable_load: false,
    enable_keyword_only_arguments: false,
    enable_positional_only_arguments: false,
    enable_types: DialectTypes::Disable,
    enable_load_reexport: false,
    enable_top_level_stmt: false,
    enable_f_strings: false,
    _non_exhaustive: (),
};

#[derive(Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepoSpec {
    pub canonical_name: String,
    pub repo_rule_name: String,
    pub repo_rule_bzl_label: String,
    pub attribute: Vec<RepoAttr>,
}

#[derive(Debug, PartialEq, Serialize)]
pub struct RepoAttr {
    pub name: String,
    #[serde(flatten)]
    pub value: AttrValue,
}

#[derive(Debug, PartialEq, Serialize)]
pub struct DictEntry<T> {
    pub key: String,
    pub value: T,
}

#[derive(Debug, PartialEq, Serialize)]
pub enum AttrValue {
    #[serde(rename = "stringValue")]
    String(String),
    #[serde(rename = "intValue")]
    Int(i64),
    #[serde(rename = "booleanValue")]
    Boolean(bool),
    #[serde(rename = "stringListValue")]
    StringList(Vec<String>),
    #[serde(rename = "stringDictValue")]
    StringDict(Vec<DictEntry<String>>),
    #[serde(rename = "labelDictUnaryValue")]
    LabelDictUnary(Vec<DictEntry<String>>),
    #[serde(rename = "stringListDictValue")]
    StringListDict(Vec<DictEntry<Vec<String>>>),
}

fn parse_string_or_label(expr: &ExprP<AstNoPayload>) -> Option<(bool, String)> {
    match expr {
        ExprP::Literal(AstLiteral::String(s)) => Some((false, s.node.clone())),
        ExprP::Call(func, args) => {
            let is_label = matches!(
                &func.node,
                ExprP::Identifier(Spanned {
                    node: IdentP { ident, payload: () },
                    ..
                }) if ident == "Label"
            );
            if !is_label || args.args.len() != 1 {
                return None;
            }
            if let ArgumentP::Positional(arg) = &args.args[0].node
                && let ExprP::Literal(AstLiteral::String(s)) = &arg.node
            {
                return Some((true, s.node.clone()));
            }
            None
        }
        _ => None,
    }
}

fn parse_int(expr: &ExprP<AstNoPayload>) -> Option<i64> {
    match expr {
        ExprP::Literal(AstLiteral::Int(Spanned {
            node: TokenInt::I32(v),
            ..
        })) => Some(i64::from(*v)),
        ExprP::Literal(AstLiteral::Int(Spanned {
            node: TokenInt::BigInt(v),
            ..
        })) => v.to_string().parse::<i64>().ok(),
        ExprP::Minus(inner) => parse_int(&inner.node).map(|v| -v),
        ExprP::Plus(inner) => parse_int(&inner.node),
        _ => None,
    }
}

fn parse_attr_value(expr: &ExprP<AstNoPayload>) -> Option<AttrValue> {
    if let Some((_, s)) = parse_string_or_label(expr) {
        return Some(AttrValue::String(s));
    }

    if let Some(n) = parse_int(expr) {
        return Some(AttrValue::Int(n));
    }

    match expr {
        ExprP::Identifier(Spanned {
            node: IdentP { ident, payload: () },
            ..
        }) => match ident.as_str() {
            "True" => Some(AttrValue::Boolean(true)),
            "False" => Some(AttrValue::Boolean(false)),
            _ => None,
        },
        ExprP::List(elems) | ExprP::Tuple(elems) => elems
            .iter()
            .map(|e| parse_string_or_label(&e.node).map(|(_, s)| s))
            .collect::<Option<Vec<_>>>()
            .map(AttrValue::StringList),
        ExprP::Dict(pairs) => {
            if pairs.is_empty() {
                return Some(AttrValue::StringDict(Vec::new()));
            }
            if matches!(pairs[0].1.node, ExprP::List(_) | ExprP::Tuple(_)) {
                let entries = pairs
                    .iter()
                    .map(|(k, v)| {
                        let (_, key) = parse_string_or_label(&k.node)?;
                        let elems = match &v.node {
                            ExprP::List(e) | ExprP::Tuple(e) => e,
                            _ => return None,
                        };
                        let value = elems
                            .iter()
                            .map(|e| parse_string_or_label(&e.node).map(|(_, s)| s))
                            .collect::<Option<Vec<_>>>()?;
                        Some(DictEntry { key, value })
                    })
                    .collect::<Option<Vec<_>>>()?;
                Some(AttrValue::StringListDict(entries))
            } else {
                let mut any_label = false;
                let mut entries = Vec::with_capacity(pairs.len());
                for (k, v) in pairs {
                    let (_, key) = parse_string_or_label(&k.node)?;
                    let (is_label, value) = parse_string_or_label(&v.node)?;
                    any_label |= is_label;
                    entries.push(DictEntry { key, value });
                }
                Some(if any_label {
                    AttrValue::LabelDictUnary(entries)
                } else {
                    AttrValue::StringDict(entries)
                })
            }
        }
        _ => None,
    }
}

fn parse_starlark_attributes(dict_src: &str) -> Option<Vec<RepoAttr>> {
    let ast = AstModule::parse(
        "attributes",
        dict_src.to_string(),
        &STARLARK_LITERAL_DIALECT,
    )
    .ok()?;
    let Spanned {
        node: StmtP::Expression(expr),
        ..
    } = ast.statement()
    else {
        return None;
    };
    let ExprP::Dict(pairs) = &expr.node else {
        return None;
    };

    let mut attrs = Vec::with_capacity(pairs.len());
    for (k, v) in pairs {
        let (_, name) = parse_string_or_label(&k.node)?;
        if let Some(value) = parse_attr_value(&v.node) {
            attrs.push(RepoAttr { name, value });
        }
    }
    Some(attrs)
}

fn parse_record(canonical_name: &str, body: &str) -> Option<RepoSpec> {
    let body = body.trim();
    if let Some(rest) = body.strip_prefix("RepoOverride[repoPath=") {
        let path = rest.strip_suffix(']')?;
        return Some(RepoSpec {
            canonical_name: canonical_name.to_string(),
            repo_rule_name: "local_repository".to_string(),
            repo_rule_bzl_label: "@@bazel_tools//tools/build_defs/repo:local.bzl".to_string(),
            attribute: vec![RepoAttr {
                name: "path".to_string(),
                value: AttrValue::String(path.to_string()),
            }],
        });
    }

    let after_id =
        body.strip_prefix("Found[repoDefinition=RepoDefinition[repoRule=RepoRule[id=")?;
    let id_end = after_id.find(", ")?;
    let id = &after_id[..id_end];
    let (rule_bzl_label, rule_name) = id.rsplit_once('%').unwrap_or(("", id));

    let name_marker = format!("}}, name={canonical_name}, originalName=");
    let attr_end = body.rfind(&name_marker)?;
    let attr_start_marker = "], attrValues=AttributeValues{attributes=";
    let attr_start = body[..attr_end].rfind(attr_start_marker)? + attr_start_marker.len();
    let dict_src = &body[attr_start..attr_end];

    let attribute = parse_starlark_attributes(dict_src)?;
    Some(RepoSpec {
        canonical_name: canonical_name.to_string(),
        repo_rule_name: rule_name.to_string(),
        repo_rule_bzl_label: rule_bzl_label.to_string(),
        attribute,
    })
}

/// Parses `bazel dump --skyframe=value --skykey_filter=^REPO_DEFINITION:` output
/// into `RepoSpec` records matching `bazel mod show_repo --output=streamed_jsonproto`.
pub fn parse_repo_definitions_dump(input: &str) -> Vec<RepoSpec> {
    let mut records: Vec<(String, String)> = Vec::new();
    let mut current_name: Option<String> = None;
    let mut current_body = String::new();

    for line in input.lines() {
        if let Some(rest) = line.strip_prefix("REPO_DEFINITION:") {
            if let Some(name) = current_name.take() {
                records.push((name, std::mem::take(&mut current_body)));
            }
            let canonical = rest.strip_prefix("@@").unwrap_or(rest).trim().to_string();
            if !canonical.is_empty() {
                current_name = Some(canonical);
            }
        } else if current_name.is_some() {
            current_body.push_str(line);
            current_body.push('\n');
        }
    }
    if let Some(name) = current_name.take() {
        records.push((name, current_body));
    }

    records
        .into_iter()
        .filter_map(|(name, body)| parse_record(&name, &body))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_http_archive_with_multiline_doc_and_labels() {
        let dump = r#"WARNING: This information is intended for consumption by developers only.
REPO_DEFINITION:@@rules_rs++rules_rust+rules_rust
Found[repoDefinition=RepoDefinition[repoRule=RepoRule[id=@@bazel_tools//tools/build_defs/repo:http.bzl%http_archive, transitiveBzlDigest=<ByteString>, recordedRepoMappingEntries={}, impl=_http_archive_impl(ctx), doc=Optional[Downloads a Bazel repository
with multiline ], attrValues=fake doc text], attributes=[], attributeIndices={}, local=false, configure=false, remotable=false, environ=[]], attrValues=AttributeValues{attributes={"integrity": "sha256-Q55FIsJ+oVKXrjZTvQAaH2YTjIPq/3X1qoY/lSPHSLo=", "strip_prefix": "rules_rust-abc", "url": "https://example.com/rules_rust.tar.gz", "patches": [Label("//third_party:a.patch"), Label("@@//third_party:b.patch")], "files": {"BUILD.bazel": Label("//third_party:BUILD")}, "remote_file_urls": {"foo": ["https://example.com/foo"]}, "patch_strip": 1}}, name=rules_rs++rules_rust+rules_rust, originalName=rules_rust]]

REPO_DEFINITION:@@bazel_tools
RepoOverride[repoPath=/nix/store/abc-install/embedded_tools]

REPO_DEFINITION:@@missing+
NotFound[]
"#;

        let specs = parse_repo_definitions_dump(dump);
        assert_eq!(specs.len(), 2);

        let archive_json: serde_json::Value = serde_json::to_value(&specs[0]).unwrap();
        assert_eq!(
            archive_json["canonicalName"],
            "rules_rs++rules_rust+rules_rust"
        );
        assert_eq!(archive_json["repoRuleName"], "http_archive");
        assert_eq!(
            archive_json["repoRuleBzlLabel"],
            "@@bazel_tools//tools/build_defs/repo:http.bzl"
        );
        assert_eq!(
            archive_json["attribute"],
            serde_json::json!([
                {"name": "integrity", "stringValue": "sha256-Q55FIsJ+oVKXrjZTvQAaH2YTjIPq/3X1qoY/lSPHSLo="},
                {"name": "strip_prefix", "stringValue": "rules_rust-abc"},
                {"name": "url", "stringValue": "https://example.com/rules_rust.tar.gz"},
                {"name": "patches", "stringListValue": ["//third_party:a.patch", "@@//third_party:b.patch"]},
                {"name": "files", "labelDictUnaryValue": [{"key": "BUILD.bazel", "value": "//third_party:BUILD"}]},
                {"name": "remote_file_urls", "stringListDictValue": [{"key": "foo", "value": ["https://example.com/foo"]}]},
                {"name": "patch_strip", "intValue": 1},
            ])
        );

        let override_json: serde_json::Value = serde_json::to_value(&specs[1]).unwrap();
        assert_eq!(
            override_json,
            serde_json::json!({
                "canonicalName": "bazel_tools",
                "repoRuleName": "local_repository",
                "repoRuleBzlLabel": "@@bazel_tools//tools/build_defs/repo:local.bzl",
                "attribute": [
                    {"name": "path", "stringValue": "/nix/store/abc-install/embedded_tools"}
                ]
            })
        );
    }
}
