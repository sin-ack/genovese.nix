// TODO: This approach cannot handle cases in which people use variable
//       substitutions in git_override/archive_override calls.  It might make
//       sense to upgrade to a full Starlark evaluator with MODULE.bazel
//       semantics emulated instead.

mod repo_defs;

use std::{
    collections::HashMap,
    path::{Path, PathBuf},
};

use base64::prelude::*;

use pound::Parse;
use starlark_syntax::{
    codemap::Spanned,
    lexer::TokenInt,
    syntax::{
        AstModule, Dialect, DialectTypes,
        ast::{ArgumentP, AstLiteral, AstNoPayload, ExprP, IdentP, StmtP},
    },
};

#[derive(Parse, Debug)]
enum Command {
    /// Parse dependencies and overrides from a `MODULE.bazel` file.
    Module {
        /// Path to the `MODULE.bazel` file.
        path: PathBuf,
    },
    /// Parse a Bazel 9 Skyframe `REPO_DEFINITION` dump into `show_repo`-compatible NDJSON.
    RepoDefinitions {
        /// Path to the Skyframe dump file.
        path: PathBuf,
    },
}

static MODULE_BAZEL_DIALECT: Dialect = Dialect {
    enable_def: false,
    enable_lambda: false,
    enable_load: false,
    enable_keyword_only_arguments: false,
    enable_positional_only_arguments: false,
    enable_types: DialectTypes::Disable,
    enable_load_reexport: false,
    enable_top_level_stmt: false,
    enable_f_strings: false,
    // Can't do ..Default::default() in const context :(
    _non_exhaustive: (),
};

pub fn into_misstep(error: starlark_syntax::Error) -> misstep::Report {
    use std::fmt;

    struct Wrapped(starlark_syntax::Error);

    impl fmt::Display for Wrapped {
        fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
            fmt::Display::fmt(&self.0, f)
        }
    }

    impl fmt::Debug for Wrapped {
        fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
            fmt::Debug::fmt(&self.0, f)
        }
    }

    impl std::error::Error for Wrapped {
        fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
            self.0.kind().source()
        }
    }

    misstep::Report::new(Wrapped(error))
}

macro_rules! declare_call_args {
    (($alias:expr) $name:ident : $($rest:tt)*) => {
        declare_call_args!($name : $($rest)*);
    };
    ($name:ident : ignored, $($rest:tt)*) => {
        declare_call_args!($($rest)*);
    };
    ($name:ident : Option<$type:ty>, $($rest:tt)*) => {
        let mut $name: Option<$type> = None;

        declare_call_args!($($rest)*);
    };
    ($name:ident : $type:ty, $($rest:tt)*) => {
        let mut $name: Option<$type> = None;

        declare_call_args!($($rest)*);
    };
    ($name:ident : $type:ty = $default:expr, $($rest:tt)*) => {
        let mut $name: $type = $default;
        declare_call_args!($($rest)*);
    };
    () => {};
}

fn parse_option_of<T>(
    arg_value: &ExprP<AstNoPayload>,
    inner_parser: impl Fn(&ExprP<AstNoPayload>) -> Option<T>,
) -> Option<Option<T>> {
    if matches!(arg_value, ExprP::Identifier(Spanned {
                    node: IdentP { ident, payload: () },
                    ..
                }) if ident == "None")
    {
        return None;
    }

    Some(inner_parser(arg_value))
}

fn parse_string_hashmap_of<T>(
    arg_value: &ExprP<AstNoPayload>,
    value_parser: impl Fn(&ExprP<AstNoPayload>) -> Option<T>,
) -> Option<HashMap<String, T>> {
    let ExprP::Dict(items) = arg_value else {
        return None;
    };

    let mut result = HashMap::new();

    for (key, value) in items {
        let key = parse_string(&key.node)?;
        let value = value_parser(&value.node)?;

        result.insert(key, value);
    }

    Some(result)
}

fn parse_vec_of<T>(
    arg_value: &ExprP<AstNoPayload>,
    value_parser: impl Fn(&ExprP<AstNoPayload>) -> Option<T>,
) -> Option<Vec<T>> {
    let ExprP::List(items) = arg_value else {
        return None;
    };

    let mut result = Vec::new();

    for item in items {
        let value = value_parser(&item.node)?;
        result.push(value);
    }

    Some(result)
}

fn parse_i32(arg_value: &ExprP<AstNoPayload>) -> Option<i32> {
    match arg_value {
        ExprP::Literal(AstLiteral::Int(Spanned {
            node: TokenInt::I32(i),
            ..
        })) => Some(*i),
        _ => None,
    }
}

fn parse_string(arg_value: &ExprP<AstNoPayload>) -> Option<String> {
    match arg_value {
        ExprP::Literal(AstLiteral::String(Spanned { node: value, .. })) => Some(value.clone()),
        _ => None,
    }
}

macro_rules! parse_call_args {
    ([$func_name:ident $arg_name:ident $arg_value:ident] [$($results:tt)*] []) => {
        match $arg_name.as_str() {
            $($results)*

            arg_name => {
                tracing::warn!(
                    "Unknown argument {} passed to {}().  If this is valid Bzlmod, dependency resolution might fail.",
                    arg_name,
                    stringify!($func_name),
                );
                continue;
            }
        }
    };
    ([$func_name:ident $arg_name:ident $arg_value:ident] [$($results:tt)*] [] $name:ident : $($rest:tt)*) => {
        parse_call_args!([$func_name $arg_name $arg_value] [$($results)*] [stringify!($name)] $name : $($rest)*);
    };
    ([$func_name:ident $arg_name:ident $arg_value:ident] [$($results:tt)*] [] ($alias:expr) $name:ident : $($rest:tt)*) => {
        parse_call_args!([$func_name $arg_name $arg_value] [$($results)*] [$alias] $name : $($rest)*);
    };
    ([$func_name:ident $arg_name:ident $arg_value:ident] [$($results:tt)*] [$alias:expr] $name:ident : ignored, $($rest:tt)*) => {
        parse_call_args!([$func_name $arg_name $arg_value] [
            $($results)*


            $alias => {
                // Ignored
            }
        ] [] $($rest)*);
    };
    ([$func_name:ident $arg_name:ident $arg_value:ident] [$($results:tt)*] [$alias:expr] $name:ident : bool $(= $default:expr)?, $($rest:tt)*) => {
        parse_call_args!([$func_name $arg_name $arg_value] [
            $($results)*

            $alias => match $arg_value {
                ExprP::Identifier(Spanned {
                    node: IdentP { ident, payload: () },
                    ..
                }) => match ident.as_str() {
                    "True" => $name = true,
                    "False" => $name = false,
                    _ => {
                        tracing::warn!(
                            value = ?$arg_value,
                            "Unknown value passed to {}({} = ...), expected True or False",
                            stringify!($func_name),
                            $alias,
                        );
                        continue;
                    }
                },
                _ => {
                    tracing::warn!(
                        value = ?$arg_value,
                        "Unknown value passed to {}({} = ...), expected True or False",
                        stringify!($func_name),
                        $alias,
                    );
                    continue;
                }
            },
        ] [] $($rest)*);
    };
    ([$func_name:ident $arg_name:ident $arg_value:ident] [$($results:tt)*] [$alias:expr] $name:ident : Option<String> $(= $default:expr)?, $($rest:tt)*) => {
        parse_call_args!([$func_name $arg_name $arg_value] [
            $($results)*

            $alias => {
                if let Some(value) = parse_option_of($arg_value, parse_string) {
                    $name = value;
                } else {
                    tracing::warn!(
                        value = ?$arg_value,
                        "Unknown value passed to {}({} = ...), expected string literal or None",
                        stringify!($func_name),
                        $alias,
                    );
                    continue;
                }
            },
        ] [] $($rest)*);
    };
    ([$func_name:ident $arg_name:ident $arg_value:ident] [$($results:tt)*] [$alias:expr] $name:ident : String $(= $default:expr)?, $($rest:tt)*) => {
        parse_call_args!([$func_name $arg_name $arg_value] [
            $($results)*

            $alias => {
                if let Some(value) = parse_string($arg_value) {
                    $name = Some(value);
                } else {
                    tracing::warn!(
                        value = ?$arg_value,
                        "Unknown value passed to {}({} = ...), expected string literal",
                        stringify!($func_name),
                        $alias,
                    );
                    continue;
                }
            },
        ] [] $($rest)*);
    };
    ([$func_name:ident $arg_name:ident $arg_value:ident] [$($results:tt)*] [$alias:expr] $name:ident : Vec<String> $(= $default:expr)?, $($rest:tt)*) => {
        parse_call_args!([$func_name $arg_name $arg_value] [
            $($results)*

            $alias => {
                if let Some(value) = parse_vec_of($arg_value, parse_string) {
                    $name = value;
                } else {
                    tracing::warn!(
                        value = ?$arg_value,
                        "Unknown value passed to {}({} = ...), expected list of string literals",
                        stringify!($func_name),
                        $alias,
                    );
                    continue;
                }
            },
        ] [] $($rest)*);
    };
    ([$func_name:ident $arg_name:ident $arg_value:ident] [$($results:tt)*] [$alias:expr] $name:ident : HashMap<String, String> $(= $default:expr)?, $($rest:tt)*) => {
        parse_call_args!([$func_name $arg_name $arg_value] [
            $($results)*

            $alias => {
                if let Some(value) = parse_string_hashmap_of($arg_value, parse_string) {
                    $name = value;
                } else {
                    tracing::warn!(
                        value = ?$arg_value,
                        "Unknown value passed to {}({} = ...), expected dict from strings to strings",
                        stringify!($func_name),
                        $alias,
                    );
                    continue;
                }
            },
        ] [] $($rest)*);
    };
    ([$func_name:ident $arg_name:ident $arg_value:ident] [$($results:tt)*] [$alias:expr] $name:ident : HashMap<String, Vec<String>> $(= $default:expr)?, $($rest:tt)*) => {
        parse_call_args!([$func_name $arg_name $arg_value] [
            $($results)*

            $alias => {
                if let Some(value) = parse_string_hashmap_of($arg_value, |arg_value| parse_vec_of(arg_value, parse_string)) {
                    $name = value;
                } else {
                    tracing::warn!(
                        value = ?$arg_value,
                        "Unknown value passed to {}({} = ...), expected dict from strings to lists of strings",
                        stringify!($func_name),
                        $alias,
                    );
                    continue;
                }
            },
        ] [] $($rest)*);
    };
    ([$func_name:ident $arg_name:ident $arg_value:ident] [$($results:tt)*] [$alias:expr] $name:ident : i32 $(= $default:expr)?, $($rest:tt)*) => {
        parse_call_args!([$func_name $arg_name $arg_value] [
            $($results)*

            $alias => {
                if let Some(value) = parse_i32($arg_value) {
                    $name = value;
                } else {
                    tracing::warn!(
                        value = ?$arg_value,
                        "Unknown value passed to {}({} = ...), expected integer",
                        stringify!($func_name),
                        $alias,
                    );
                    continue;
                }
            },
        ] [] $($rest)*);
    };
}

macro_rules! lock_args {
    ([$func_name:ident] ($alias:expr) $name:ident : $($rest:tt)*) => {
        lock_args!([$func_name] $name : $($rest)*);
    };
    ([$func_name:ident] $name:ident : ignored, $($rest:tt)*) => {
        lock_args!([$func_name] $($rest)*);
    };
    ([$func_name:ident] $name:ident : Option<$type:ty>, $($rest:tt)*) => {
        let $name = $name;
        lock_args!([$func_name] $($rest)*);
    };
    ([$func_name:ident] $name:ident : $type:ty = $default:expr, $($rest:tt)*) => {
        let $name = $name;
        lock_args!([$func_name] $($rest)*);
    };
    ([$func_name:ident] $name:ident : $type:ty, $($rest:tt)*) => {
        let Some($name) = $name else {
            tracing::error!(
                "Required argument {} not provided in {}().  Skipping.",
                stringify!($name),
                stringify!($func_name),
            );
            continue;
        };

        lock_args!([$func_name] $($rest)*);
    };
    ([$func_name:ident]) => {};
}

macro_rules! parse_call {
    ($expr:ident, {
        $($func_name:ident ($($func_args:tt)*) => $body:block),*
    }) => {
        let ExprP::Call(reference, args) = $expr else {
            tracing::debug!(expr = ?$expr, "Expression not a call, skipping");
            continue;
        };
        let Spanned {
            node:
                ExprP::Identifier(Spanned {
                    node: IdentP { ident, payload: () },
                    ..
                }),
            ..
        } = &**reference
        else {
            tracing::debug!(?reference, "Unknown call expr reference shape, skipping");
            continue;
        };

        match ident.as_str() {
            $(
                stringify!($func_name) => {
                    declare_call_args!($($func_args)*);

                    for Spanned { node: arg, .. } in &args.args {
                        let ArgumentP::Named(
                            Spanned { node: arg_name, .. },
                            Spanned { node: value, .. },
                        ) = &arg
                        else {
                            tracing::warn!(
                                ?arg,
                                "Unknown argument passed to {}.  If this is valid Bzlmod, dependency resolution might fail.",
                                stringify!($func_name),
                            );
                            continue;
                        };

                        parse_call_args!([$func_name arg_name value] [] [] $($func_args)*);
                    }

                    lock_args!([$func_name] $($func_args)*);

                    $body
                }
            ),*
            ident => {
                tracing::debug!(?ident, "Skipping unknown call");
                continue;
            }
        }
    }
}

#[derive(Debug)]
enum NixExpr {
    Null,
    Int(i32),
    Bool(bool),
    String(String),
    Ident(String),
    List(Vec<NixExpr>),
    AttrSet(HashMap<String, NixExpr>),
    Call(Box<NixExpr>, Box<NixExpr>),
}

impl std::fmt::Display for NixExpr {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            &NixExpr::Null => write!(f, "null"),
            &NixExpr::Int(i) => write!(f, "{i}"),
            &NixExpr::Bool(b) => {
                if b {
                    write!(f, "true")
                } else {
                    write!(f, "false")
                }
            }
            NixExpr::String(s) => {
                write!(f, "\"")?;

                for char in s.chars() {
                    match char {
                        '\n' => write!(f, "\\n")?,
                        '\t' => write!(f, "\\t")?,
                        '\r' => write!(f, "\\r")?,
                        _ => write!(f, "{char}")?,
                    }
                }

                write!(f, "\"")
            }
            // TODO: Check allowed characters
            NixExpr::Ident(s) => write!(f, "{s}"),

            NixExpr::List(items) => {
                write!(f, "[")?;

                for (i, item) in items.iter().enumerate() {
                    if i > 0 {
                        write!(f, " ")?;
                    }

                    write!(f, "{item}")?;
                }

                write!(f, "]")
            }
            NixExpr::AttrSet(attrs) => {
                write!(f, "{{ ")?;

                for (i, (key, value)) in attrs.iter().enumerate() {
                    if i > 0 {
                        write!(f, " ")?;
                    }

                    // TODO: Escape key
                    write!(f, "\"{key}\" = {value};")?;
                }

                write!(f, " }}")
            }
            NixExpr::Call(reference, arg) => {
                write!(f, "(({reference}) ({arg}))")
            }
        }
    }
}

#[derive(Debug)]
enum FileSource {
    Inline(String),
    Local(String),
    Remote {
        urls: Vec<String>,
        integrity: String,
    },
}

impl FileSource {
    pub fn to_nix(&self) -> NixExpr {
        match self {
            FileSource::Inline(content) => NixExpr::AttrSet(HashMap::from_iter([
                ("type".to_string(), NixExpr::String("inline".to_string())),
                ("content".to_string(), NixExpr::String(content.to_string())),
            ])),
            // TODO: Add test coverage for this
            FileSource::Local(label) => NixExpr::AttrSet(HashMap::from_iter([
                ("type".to_string(), NixExpr::String("local".to_string())),
                ("label".to_string(), NixExpr::String(label.to_string())),
            ])),
            // TODO: Add test coverage for this
            FileSource::Remote { urls, integrity } => NixExpr::AttrSet(HashMap::from_iter([
                ("type".to_string(), NixExpr::String("remote".to_string())),
                (
                    "urls".to_string(),
                    (NixExpr::List(
                        urls.iter()
                            .map(|url| NixExpr::String(url.clone()))
                            .collect(),
                    )),
                ),
                ("hash".to_string(), NixExpr::String(integrity.to_string())),
            ])),
        }
    }

    pub fn to_nix_call(&self) -> NixExpr {
        NixExpr::Call(
            Box::new(NixExpr::Ident("fileSource".to_string())),
            Box::new(self.to_nix()),
        )
    }
}

#[derive(Debug)]
enum ModuleSource {
    Registry {
        version: Option<String>,
        repo_name: Option<String>,
        dev_dependency: bool,
        registry: Option<String>,
    },
    Archive {
        archive: FileSource,
        archive_type: Option<String>,
        strip_prefix: Option<String>,
        strip_components: i32,
        add_prefix: Option<String>,
        build_file: Option<FileSource>,
        remote_files: Vec<(String, FileSource)>,
        remote_patches: Vec<FileSource>,
        // Sadly this is separate for some bizarre reason.
        remote_patch_strip: i32,
        remote_module_file: Option<FileSource>,
        local_patches: Vec<FileSource>,
        patch_strip: i32,
        patch_args: Vec<String>,
        local_files: Vec<(String, FileSource)>,
    },
    Git {
        remote: String,
        commit: String,

        // TODO: Add a test for sparse checkouts
        sparse_checkout: Option<Vec<String>>,
        // TODO: Add a test for shallow clones
        shallow_since: Option<String>,

        init_submodules: bool,
        recursive_init_submodules: bool,

        build_file: Option<FileSource>,

        patch_args: Vec<String>,
        patch_cmds: Vec<String>,
        patch_tool: Option<String>,
        patches: Vec<FileSource>,

        remote_patches: Vec<FileSource>,
        remote_patch_strip: i32,

        add_prefix: Option<String>,
        strip_prefix: Option<String>,
    },
}

impl ModuleSource {
    pub fn to_nix(&self, canonical_name: &str) -> NixExpr {
        match self {
            ModuleSource::Registry {
                version,
                repo_name,
                dev_dependency,
                registry,
            } => {
                let mut args = HashMap::new();

                if let Some(version) = version {
                    args.insert("version".to_string(), NixExpr::String(version.clone()));
                }

                if let Some(repo_name) = repo_name {
                    args.insert("repoName".to_string(), NixExpr::String(repo_name.clone()));
                } else {
                    args.insert("repoName".to_string(), NixExpr::Null);
                }

                args.insert("devDependency".to_string(), NixExpr::Bool(*dev_dependency));

                if let Some(registry) = registry {
                    args.insert("registry".to_string(), NixExpr::String(registry.clone()));
                }

                NixExpr::Call(
                    Box::new(NixExpr::Ident("registrySource".to_string())),
                    Box::new(NixExpr::AttrSet(args)),
                )
            }
            ModuleSource::Archive {
                archive,
                archive_type,
                strip_prefix,
                strip_components,
                add_prefix,
                build_file,
                remote_files,
                remote_patches,
                remote_patch_strip,
                remote_module_file,
                local_patches,
                patch_strip,
                patch_args,
                local_files,
            } => {
                let mut args = HashMap::new();

                args.insert(
                    "canonicalName".to_string(),
                    NixExpr::String(canonical_name.to_string()),
                );

                args.insert("archiveDrv".to_string(), archive.to_nix_call());

                if let Some(archive_type) = archive_type {
                    args.insert(
                        "archiveType".to_string(),
                        NixExpr::String(archive_type.to_string()),
                    );
                }

                if let Some(strip_prefix) = strip_prefix {
                    args.insert(
                        "stripPrefix".to_string(),
                        NixExpr::String(strip_prefix.to_string()),
                    );
                }

                args.insert(
                    "stripComponents".to_string(),
                    NixExpr::Int(*strip_components),
                );

                if let Some(add_prefix) = add_prefix {
                    args.insert(
                        "addPrefix".to_string(),
                        NixExpr::String(add_prefix.to_string()),
                    );
                }

                if let Some(build_file) = build_file {
                    args.insert("buildFileDrv".to_string(), build_file.to_nix_call());
                }

                args.insert(
                    "remoteFiles".to_string(),
                    NixExpr::List(
                        remote_files
                            .iter()
                            .map(|(path, source)| {
                                NixExpr::AttrSet(HashMap::from_iter([
                                    ("path".to_string(), NixExpr::String(path.to_string())),
                                    ("drv".to_string(), source.to_nix_call()),
                                ]))
                            })
                            .collect(),
                    ),
                );

                args.insert(
                    "remotePatches".to_string(),
                    NixExpr::List(
                        remote_patches
                            .iter()
                            .map(|source| source.to_nix_call())
                            .collect(),
                    ),
                );

                args.insert(
                    "remotePatchStrip".to_string(),
                    NixExpr::Int(*remote_patch_strip),
                );

                if let Some(remote_module_file) = remote_module_file {
                    args.insert(
                        "remoteModuleFileDrv".to_string(),
                        remote_module_file.to_nix_call(),
                    );
                }

                args.insert(
                    "localPatches".to_string(),
                    NixExpr::List(
                        local_patches
                            .iter()
                            .map(|source| source.to_nix_call())
                            .collect(),
                    ),
                );

                args.insert("patchStrip".to_string(), NixExpr::Int(*patch_strip));

                args.insert(
                    "patchArgs".to_string(),
                    NixExpr::List(
                        patch_args
                            .iter()
                            .map(|arg| NixExpr::String(arg.to_string()))
                            .collect(),
                    ),
                );

                args.insert(
                    "localFiles".to_string(),
                    NixExpr::List(
                        local_files
                            .iter()
                            .map(|(path, source)| {
                                NixExpr::AttrSet(HashMap::from_iter([
                                    ("path".to_string(), NixExpr::String(path.to_string())),
                                    ("pathSrc".to_string(), source.to_nix_call()),
                                ]))
                            })
                            .collect(),
                    ),
                );

                NixExpr::Call(
                    Box::new(NixExpr::Ident("archiveSource".to_string())),
                    Box::new(NixExpr::AttrSet(args)),
                )
            }
            ModuleSource::Git {
                remote,
                commit,
                sparse_checkout,
                shallow_since,
                init_submodules,
                recursive_init_submodules,
                build_file,
                patch_args,
                patch_cmds,
                patch_tool,
                patches,
                remote_patches,
                remote_patch_strip,
                add_prefix,
                strip_prefix,
            } => {
                let mut args = HashMap::new();

                args.insert("remote".to_string(), NixExpr::String(remote.to_string()));
                args.insert("commit".to_string(), NixExpr::String(commit.to_string()));

                if let Some(sparse_checkout) = sparse_checkout {
                    args.insert(
                        "sparseCheckout".to_string(),
                        NixExpr::List(
                            sparse_checkout
                                .iter()
                                .map(|pattern| NixExpr::String(pattern.to_string()))
                                .collect(),
                        ),
                    );
                }

                if let Some(shallow_since) = shallow_since {
                    args.insert(
                        "shallowSince".to_string(),
                        NixExpr::String(shallow_since.to_string()),
                    );
                }

                args.insert(
                    "initSubmodules".to_string(),
                    NixExpr::Bool(*init_submodules),
                );
                args.insert(
                    "recursiveInitSubmodules".to_string(),
                    NixExpr::Bool(*recursive_init_submodules),
                );

                if let Some(build_file) = build_file {
                    args.insert("buildFile".to_string(), build_file.to_nix());
                }

                args.insert(
                    "patchArgs".to_string(),
                    NixExpr::List(
                        patch_args
                            .iter()
                            .map(|arg| NixExpr::String(arg.to_string()))
                            .collect(),
                    ),
                );
                args.insert(
                    "patchCmds".to_string(),
                    NixExpr::List(
                        patch_cmds
                            .iter()
                            .map(|cmd| NixExpr::String(cmd.to_string()))
                            .collect(),
                    ),
                );
                if let Some(patch_tool) = patch_tool {
                    args.insert(
                        "patchTool".to_string(),
                        NixExpr::String(patch_tool.to_string()),
                    );
                }
                if !patches.is_empty() {
                    args.insert(
                        "patches".to_string(),
                        NixExpr::List(patches.iter().map(|patch| patch.to_nix()).collect()),
                    );
                }

                if !remote_patches.is_empty() {
                    args.insert(
                        "remotePatches".to_string(),
                        NixExpr::List(remote_patches.iter().map(|patch| patch.to_nix()).collect()),
                    );
                }
                args.insert(
                    "remotePatchStrip".to_string(),
                    NixExpr::Int(*remote_patch_strip),
                );

                if let Some(add_prefix) = add_prefix {
                    args.insert(
                        "addPrefix".to_string(),
                        NixExpr::String(add_prefix.to_string()),
                    );
                }
                if let Some(strip_prefix) = strip_prefix {
                    args.insert(
                        "stripPrefix".to_string(),
                        NixExpr::String(strip_prefix.to_string()),
                    );
                }

                NixExpr::Call(
                    Box::new(NixExpr::Ident("gitSource".to_string())),
                    Box::new(NixExpr::AttrSet(args)),
                )
            }
        }
    }
}

/// Compute Bazel 8+'s canonical repository name for a single-version /
/// non-registry-overridden Bzlmod module.
///
/// Bazel appends `+` to every module's canonical repo name except for the
/// two backwards-compatibility `WELL_KNOWN_MODULES` (`bazel_tools` and
/// `platforms`).  See:
/// - https://github.com/bazelbuild/bazel/blob/fdd85c86597d252bae5d231324971832508ed6db/src/main/java/com/google/devtools/build/lib/bazel/bzlmod/ModuleKey.java#L44-L56
/// - https://github.com/bazelbuild/bazel/blob/fdd85c86597d252bae5d231324971832508ed6db/src/main/java/com/google/devtools/build/lib/bazel/bzlmod/ModuleKey.java#L97-L128
fn canonical_repo_name(module_name: &str) -> String {
    match module_name {
        "bazel_tools" | "platforms" => module_name.to_string(),
        _ => format!("{module_name}+"),
    }
}

fn normalize_local_label(label: String, root_repo_name: Option<&str>) -> String {
    if let Some(root_repo) = root_repo_name {
        if let Some(rest) = label.strip_prefix(&format!("@{root_repo}//")) {
            return format!("//{rest}");
        }
        if let Some(rest) = label.strip_prefix(&format!("@@{root_repo}//")) {
            return format!("//{rest}");
        }
    }
    label
}

fn label_to_relative_path(label: &str, root_repo_name: Option<&str>) -> Option<PathBuf> {
    let normalized = normalize_local_label(label.to_string(), root_repo_name);
    if normalized.starts_with('@')
        && !normalized.starts_with("@//")
        && !normalized.starts_with("@@//")
    {
        return None;
    }

    let stripped = normalized
        .strip_prefix("@@//")
        .or_else(|| normalized.strip_prefix("@//"))
        .or_else(|| normalized.strip_prefix("//"))
        .or_else(|| normalized.strip_prefix(':'))
        .unwrap_or(&normalized);

    let rel = match stripped.split_once(':') {
        Some(("", target)) => target.to_string(),
        Some((pkg, target)) => format!("{pkg}/{target}"),
        None => stripped.to_string(),
    };
    Some(PathBuf::from(rel))
}

fn extract_include_label(expr: &ExprP<AstNoPayload>) -> Option<String> {
    let ExprP::Call(reference, args) = expr else {
        return None;
    };
    let Spanned {
        node:
            ExprP::Identifier(Spanned {
                node: IdentP { ident, payload: () },
                ..
            }),
        ..
    } = &**reference
    else {
        return None;
    };

    if ident.as_str() != "include" {
        return None;
    }

    for Spanned { node: arg, .. } in &args.args {
        let value = match arg {
            ArgumentP::Positional(Spanned { node, .. }) => node,
            ArgumentP::Named(Spanned { node: name, .. }, Spanned { node, .. })
                if name.as_str() == "label" =>
            {
                node
            }
            _ => continue,
        };

        if let ExprP::Literal(AstLiteral::String(Spanned { node: s, .. })) = value {
            return Some(s.clone());
        }
    }

    None
}

fn parse_module(path: &Path) -> misstep::Result<()> {
    let root_dir = path.parent().unwrap_or_else(|| Path::new("."));
    let mut root_repo_name: Option<String> = None;
    let mut modules = HashMap::new();
    let mut visited = std::collections::HashSet::new();

    parse_module_file(
        path,
        root_dir,
        &mut root_repo_name,
        &mut modules,
        &mut visited,
    )?;

    println!("{{");
    println!("  fileSource,");
    println!("  gitSource,");
    println!("  archiveSource,");
    println!("  registrySource,");
    println!("}}:");
    println!("{{");
    println!("  modules = [");

    for (module_name, source) in modules {
        let canonical_name = canonical_repo_name(&module_name);
        println!("    {{");
        println!("      name = {};", NixExpr::String(module_name));
        println!(
            "      canonicalName = {};",
            NixExpr::String(canonical_name.clone())
        );
        println!("      source = {};", source.to_nix(&canonical_name));
        println!("    }}");
    }

    println!("  ];");
    println!("}}");

    Ok(())
}

fn parse_module_file(
    path: &Path,
    root_dir: &Path,
    root_repo_name: &mut Option<String>,
    modules: &mut HashMap<String, ModuleSource>,
    visited: &mut std::collections::HashSet<PathBuf>,
) -> misstep::Result<()> {
    if !visited.insert(path.to_path_buf()) {
        return Ok(());
    }

    let module = AstModule::parse_file(path, &MODULE_BAZEL_DIALECT).map_err(into_misstep)?;
    tracing::trace!(?module, "Parsed AST module");

    let stmts = match module.statement() {
        // If the file contains only a single statement (e.g. a single module()
        // line with no bazel_deps specified), the parse result is a single
        // Expression() instead of Statements().
        stmt if matches!(stmt.node, StmtP::Expression(_)) => vec![stmt.clone()],
        Spanned {
            node: StmtP::Statements(stmts),
            ..
        } => stmts.clone(),
        unknown => panic!("Unexpected root node in MODULE.bazel file: {unknown:?}"),
    };
    tracing::trace!(?stmts, "Normalized statements");

    for stmt in stmts {
        let Spanned {
            node: StmtP::Expression(Spanned { node: expr, .. }),
            ..
        } = &stmt
        else {
            tracing::debug!(?stmt, "Skipping unknown statement");
            continue;
        };

        if let Some(include_label) = extract_include_label(expr) {
            if let Some(rel_path) =
                label_to_relative_path(&include_label, root_repo_name.as_deref())
            {
                let included_path = root_dir.join(rel_path);
                tracing::debug!(?include_label, ?included_path, "Following include()");
                parse_module_file(&included_path, root_dir, root_repo_name, modules, visited)?;
            } else {
                tracing::warn!(
                    ?include_label,
                    "Ignoring non-root include() label in MODULE.bazel"
                );
            }
            continue;
        }

        parse_call!(expr, {
            module(
                name: Option<String> = None,
                version: ignored,
                compatibility_level: ignored,
                repo_name: Option<String> = None,
                bazel_compatibility: ignored,
            ) => {
                tracing::debug!(?name, ?repo_name, "Parsed module()");
                *root_repo_name = repo_name.or(name);
            },
            // Since we're parsing the top-level MODULE.bazel, we must
            // include dev_deps as well, so we don't handle it here.  We
            // do however handle the repo_name arg, including the case where
            // repo_name = None (so the bazel_dep contributes only in
            // version resolution but is otherwise not used in the
            // repository).
            bazel_dep(
                name: String,
                version: Option<String> = None,
                repo_name: Option<String> = Some("".to_string()),
                // Ignored by Bazel 9+, was not used properly before anyway.
                max_compatibility_level: ignored,
                dev_dependency: bool = false,
            ) => {
                tracing::debug!(
                    ?name,
                    ?version,
                    ?repo_name,
                    ?dev_dependency,
                    "Parsed a bazel_dep",
                );

                modules.insert(name, ModuleSource::Registry {
                    version,
                    repo_name,
                    dev_dependency,
                    // TODO: This is currently always None, but single_version_override
                    //       should be able to set it.
                    registry: None,
                });
            },

            archive_override(
                module_name: String,
                add_prefix: Option<String> = None,
                // TODO: Support auth_patterns
                auth_patterns: ignored,
                build_file: Option<String> = None,
                build_file_content: Option<String> = None,
                // TODO: Support canonical_id
                canonical_id: ignored,
                files: HashMap<String, String> = HashMap::new(),
                integrity: Option<String> = None,
                // TODO: Support netrc
                netrc: ignored,
                patch_args: Vec<String> = vec![],
                patch_cmds: Vec<String> = vec![],
                patch_cmds_win: ignored,
                patch_strip: i32 = 0,
                patch_tool: Option<String> = None,
                patches: Vec<String> = vec![],
                remote_file_integrity: HashMap<String, String> = HashMap::new(),
                remote_file_urls: HashMap<String, Vec<String>> = HashMap::new(),
                remote_module_file_integrity: Option<String> = None,
                remote_module_file_urls: Vec<String> = vec![],
                remote_patch_strip: i32 = 0,
                remote_patches: HashMap<String, String> = HashMap::new(),
                sha256: Option<String> = None,
                strip_components: i32 = 0,
                strip_prefix: Option<String> = None,
                ("type") r#type: Option<String> = None,
                url: Option<String> = None,
                urls: Vec<String> = vec![],
                workspace_file: ignored,
                workspace_file_content: ignored,
            ) => {
                tracing::debug!(
                    ?module_name,
                    ?add_prefix,
                    ?build_file,
                    ?build_file_content,
                    ?files,
                    ?integrity,
                    ?patch_args,
                    ?patch_cmds,
                    ?patch_strip,
                    ?patch_tool,
                    ?patches,
                    ?remote_file_integrity,
                    ?remote_file_urls,
                    ?remote_patch_strip,
                    ?remote_patches,
                    ?sha256,
                    ?strip_components,
                    ?strip_prefix,
                    ?r#type,
                    ?url,
                    ?urls,
                    "Parsed an archive_override",
                );

                let urls = if let Some(url) = url {
                    if !urls.is_empty() {
                        tracing::error!(?module_name, "Both `url` and `urls` specified in archive_override.  Skipping.");
                        continue;
                    }

                    vec![url]
                } else {
                    if urls.is_empty() {
                        tracing::error!(?module_name, "archive_override specifies neither `url` nor `urls`.  Skipping.");
                        continue;
                    }

                    urls.clone()
                };

                let integrity = if let Some(integrity) = integrity {
                    if sha256.is_some() {
                        tracing::warn!(
                            ?module_name,
                            "archive_override specifies both integrity and sha256.  Preferring \
                             integrity argument."
                        );
                    }
                    integrity
                } else if let Some(sha256) = sha256 {
                    let bytes = match hex::decode(&sha256) {
                        Ok(bytes) => bytes,
                        Err(e) => {
                            tracing::error!(
                                ?module_name,
                                ?sha256,
                                error = %e,
                                "Invalid sha256 hash in archive_override.  Skipping archive_override statement.",
                            );
                            continue;
                        }
                    };

                    format!("sha256-{}", BASE64_STANDARD.encode(bytes))
                } else {
                    tracing::error!(
                        ?module_name,
                        "archive_override specifies neither integrity nor sha256.  Integrity \
                         arguments are required for genovese.nix.  Skipping archive_override."
                    );
                    continue;
                };

                if !patch_cmds.is_empty() {
                    tracing::warn!(
                        ?module_name,
                        ?patch_cmds,
                        "archive_override specifies `patch_cmds`, which is not yet supported by materializeHttpArchive."
                    );
                }

                if patch_tool.is_some() {
                    tracing::warn!(
                        ?module_name,
                        ?patch_tool,
                        "archive_override specifies `patch_tool`, which is not yet supported by materializeHttpArchive."
                    );
                }

                let local_files = files
                    .into_iter()
                    .map(|(path, label)| {
                        (
                            path,
                            FileSource::Local(normalize_local_label(
                                label,
                                root_repo_name.as_deref(),
                            )),
                        )
                    })
                    .collect();

                let mut remote_files = Vec::new();
                let mut remote_file_integrity = remote_file_integrity;
                for (path, urls) in remote_file_urls.into_iter() {
                    let Some(integrity) = remote_file_integrity.remove(&path) else {
                        tracing::error!(
                            ?module_name,
                            ?path,
                            "archive_override remote_file_urls specifies a path that does not \
                             have a corresponding remote_file_integrity value.  Integrity arguments \
                             are required for genovese.nix.  Skipping archive_override."
                        );
                        continue;
                    };

                    remote_files.push((path, FileSource::Remote { urls, integrity }));
                }

                let remote_module_file = if !remote_module_file_urls.is_empty() {
                    let Some(integrity) = remote_module_file_integrity else {
                        tracing::error!(
                            ?module_name,
                            "archive_override specifies remote_module_file_urls without \
                             remote_module_file_integrity.  Integrity arguments are required \
                             for genovese.nix.  Skipping archive_override."
                        );
                        continue;
                    };

                    Some(FileSource::Remote {
                        urls: remote_module_file_urls,
                        integrity,
                    })
                } else {
                    None
                };

                let build_file = if let Some(build_file_content) = build_file_content {
                    if build_file.is_some() {
                        tracing::warn!(?module_name, "archive_override specifies both `build_file` and `build_file_content`.  Preferring `build_file_content`.");
                    }

                    Some(FileSource::Inline(build_file_content))
                } else {
                    build_file.map(|label| {
                        FileSource::Local(normalize_local_label(label, root_repo_name.as_deref()))
                    })
                };

                let local_patches = patches
                    .into_iter()
                    .map(|label| {
                        FileSource::Local(normalize_local_label(label, root_repo_name.as_deref()))
                    })
                    .collect();
                let remote_patches = remote_patches
                    .into_iter()
                    .map(|(url, integrity)| FileSource::Remote {
                        urls: vec![url],
                        integrity,
                    })
                    .collect();

                modules.insert(
                    module_name,
                    ModuleSource::Archive {
                        archive: FileSource::Remote { urls, integrity },
                        archive_type: r#type,
                        strip_prefix,
                        strip_components,
                        add_prefix,
                        build_file,
                        remote_files,
                        remote_patches,
                        remote_patch_strip,
                        remote_module_file,
                        local_patches,
                        patch_strip,
                        patch_args,
                        local_files,
                    },
                );
            },

            git_override(
                module_name: String,
                add_prefix: Option<String> = None,
                branch: Option<String> = None,
                build_file: Option<String> = None,
                build_file_content: Option<String> = None,
                // TODO: Support canonical_id
                canonical_id: ignored,
                commit: Option<String> = None,
                init_submodules: bool = false,
                patch_args: Vec<String> = vec![],
                patch_cmds: Vec<String> = vec![],
                patch_cmds_win: ignored,
                patch_strip: i32 = 0,
                patch_tool: Option<String> = None,
                patches: Vec<String> = vec![],
                recursive_init_submodules: bool = false,
                remote: String,
                remote_module_file_integrity: ignored,
                remote_module_file_urls: ignored,
                remote_patch_strip: i32 = 0,
                remote_patches: HashMap<String, String> = HashMap::new(),
                shallow_since: Option<String> = None,
                sparse_checkout_file: Option<String> = None,
                sparse_checkout_patterns: Vec<String> = vec![],
                strip_prefix: Option<String> = None,
                tag: Option<String> = None,
                verbose: ignored,
                workspace_file: ignored,
                workspace_file_content: ignored,
            ) => {
                tracing::debug!(
                    ?module_name,
                    ?add_prefix,
                    ?branch,
                    ?build_file,
                    ?build_file_content,
                    ?commit,
                    ?init_submodules,
                    ?patch_args,
                    ?patch_cmds,
                    ?patch_strip,
                    ?patch_tool,
                    ?patches,
                    ?recursive_init_submodules,
                    ?remote,
                    ?remote_patch_strip,
                    ?remote_patches,
                    ?shallow_since,
                    ?sparse_checkout_file,
                    ?sparse_checkout_patterns,
                    ?strip_prefix,
                    ?tag,
                    "Parsed a git_override",
                );

                let commit = if let Some(commit) = commit {
                    commit
                } else if branch.is_some() || tag.is_some() {
                    tracing::error!(?module_name, "genovese.nix does not support specifying a git_override with `branch` or `tag`.  Please pin by `commit` instead.  Skipping git_override.");
                    continue;
                } else {
                    tracing::error!(?module_name, "git_override is missing any pins.  This shouldn't be valid in the first place.  Skipping.");
                    continue;
                };

                let build_file = if let Some(build_file_content) = build_file_content {
                    if build_file.is_some() {
                        tracing::warn!(?module_name, "git_override specifies both `build_file` and `build_file_content`.  Preferring `build_file_content`.");
                    }

                    Some(FileSource::Inline(build_file_content))
                } else {
                    build_file.map(|label| {
                        FileSource::Local(normalize_local_label(label, root_repo_name.as_deref()))
                    })
                };

                let sparse_checkout = if !sparse_checkout_patterns.is_empty() {
                    Some(sparse_checkout_patterns)
                } else if let Some(sparse_checkout_file) = sparse_checkout_file {
                    let file = std::fs::read_to_string(PathBuf::from(sparse_checkout_file))?;
                    let mut patterns = Vec::new();

                    for line in file.lines() {
                        if line.starts_with("#") {
                            continue;
                        }

                        patterns.push(line.to_string());
                    }

                    Some(patterns)
                } else {
                    None
                };

                let patches = patches
                    .into_iter()
                    .map(|label| {
                        FileSource::Local(normalize_local_label(label, root_repo_name.as_deref()))
                    })
                    .collect();
                let remote_patches = remote_patches.into_iter().map(|(url, integrity)| FileSource::Remote { urls: vec![url], integrity }).collect();

                modules.insert(module_name, ModuleSource::Git {
                    remote,
                    commit,

                    sparse_checkout,
                    shallow_since,

                    init_submodules,
                    recursive_init_submodules,

                    build_file,

                    patch_args,
                    patch_cmds,
                    patch_tool,
                    patches,

                    remote_patches,
                    remote_patch_strip,

                    add_prefix,
                    strip_prefix,
                });
            },

            local_path_override(
                module_name: String,
                path: String,
            ) => {
                tracing::debug!(
                    ?module_name,
                    ?path,
                    "Parsed a local_path_override",
                );

                // We currently don't do anything here.  Perhaps we should check
                // that the local path is within the given vendor directory.
            },

            single_version_override(
                module_name: String,
                version: Option<String>,
                registry: Option<String>,
                patches: Vec<String> = vec![],
                patch_cmds: Vec<String> = vec![],
                patch_strip: i32 = 0,
            ) => {
                tracing::warn!(
                    ?module_name,
                    ?version,
                    ?registry,
                    ?patches,
                    ?patch_cmds,
                    ?patch_strip,
                    "TODO: Handle single_version_override"
                );

                // TODO: Find the existing module in the list and attach patches/
                //       fix version/set registry.  If version doesn't exist
                //       at top level then just ignore.
            }
        });
    }

    Ok(())
}

fn parse_repo_definitions(path: &Path) -> misstep::Result<()> {
    let input = std::fs::read_to_string(path)?;
    for spec in repo_defs::parse_repo_definitions_dump(&input) {
        println!("{}", serde_json::to_string(&spec)?);
    }
    Ok(())
}

fn main() -> misstep::Result<()> {
    tracing_subscriber::fmt()
        .compact()
        .with_env_filter(tracing_subscriber::EnvFilter::from_default_env())
        .with_writer(std::io::stderr)
        .init();

    let command = Command::parse();
    tracing::trace!(?command, "Parsed command");

    match command {
        Command::Module { path } => parse_module(&path),
        Command::RepoDefinitions { path } => parse_repo_definitions(&path),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_cli_subcommands() {
        assert!(matches!(
            Command::try_parse_from(["module", "MODULE.bazel"]),
            Ok(Command::Module { path }) if path == Path::new("MODULE.bazel")
        ));
        assert!(matches!(
            Command::try_parse_from(["repo-definitions", "repo.dump"]),
            Ok(Command::RepoDefinitions { path }) if path == Path::new("repo.dump")
        ));
    }

    #[test]
    fn resolves_include_labels() {
        assert_eq!(
            label_to_relative_path("//tools:bazlets.MODULE.bazel", Some("gerrit")),
            Some(PathBuf::from("tools/bazlets.MODULE.bazel"))
        );
        assert_eq!(
            label_to_relative_path(":extra.MODULE.bazel", Some("gerrit")),
            Some(PathBuf::from("extra.MODULE.bazel"))
        );
        assert_eq!(
            label_to_relative_path("@gerrit//sub:a.MODULE.bazel", Some("gerrit")),
            Some(PathBuf::from("sub/a.MODULE.bazel"))
        );
        assert_eq!(
            label_to_relative_path("@other//sub:a.MODULE.bazel", Some("gerrit")),
            None
        );
    }
}
