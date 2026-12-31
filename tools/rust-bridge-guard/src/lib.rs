//! Structural checks for registered FRB secret-input boundaries. Not linked into the app.
use proc_macro2::Span;
use quote::ToTokens;
use serde::Deserialize;
use syn::{spanned::Spanned, visit::Visit, Expr, Item, Pat, Stmt};

type Result<T> = std::result::Result<T, String>;
#[derive(Deserialize)]
struct Input {
    namespace: String,
    name: String,
    parameter: String,
    rust_type: String,
    index: usize,
    #[serde(default)]
    normal: bool,
}
fn inputs() -> Vec<Input> {
    serde_json::from_str(include_str!(
        "../../../scripts/rust_bridge_secret_inputs.json"
    ))
    .unwrap()
}
fn text(value: &impl ToTokens) -> String {
    value
        .to_token_stream()
        .to_string()
        .chars()
        .filter(|c| !c.is_whitespace())
        .collect()
}
fn need(ok: bool, message: impl Into<String>) -> Result<()> {
    if ok {
        Ok(())
    } else {
        Err(message.into())
    }
}
fn block(expr: &Expr) -> Result<&syn::Block> {
    match expr {
        Expr::Block(b) => Ok(&b.block),
        _ => Err("Expected block".into()),
    }
}
fn last_expr(b: &syn::Block) -> Result<&Expr> {
    match b.stmts.last() {
        Some(Stmt::Expr(e, _)) => Ok(e),
        _ => Err("Expected final expression".into()),
    }
}
fn path(expr: &Expr, expected: &str) -> bool {
    matches!(expr, Expr::Path(p) if text(p) == expected)
}
struct Uses<'a> {
    variable: &'a str,
    target: &'a str,
    references: usize,
    bindings: usize,
    calls: Vec<syn::ExprCall>,
    macros: bool,
    opaque_method: bool,
}
impl<'ast> Visit<'ast> for Uses<'_> {
    fn visit_expr_path(&mut self, e: &'ast syn::ExprPath) {
        if e.path.is_ident(self.variable) {
            self.references += 1;
        }
        syn::visit::visit_expr_path(self, e);
    }
    fn visit_pat_ident(&mut self, p: &'ast syn::PatIdent) {
        if p.ident == self.variable {
            self.bindings += 1;
        }
        syn::visit::visit_pat_ident(self, p);
    }
    fn visit_expr_call(&mut self, e: &'ast syn::ExprCall) {
        if path(&e.func, self.target) {
            self.calls.push(e.clone());
        }
        syn::visit::visit_expr_call(self, e);
    }
    fn visit_macro(&mut self, m: &'ast syn::Macro) {
        // FRB locks opaque receivers in argument order. Permit only its
        // literal lock descriptors, never arbitrary expressions in vec!.
        if self.opaque_method {
            if m.path.is_ident("unreachable") && m.tokens.is_empty() {
                return;
            }
            if m.path.is_ident("vec") {
                let args = syn::punctuated::Punctuated::<Expr, syn::Token![,]>::parse_terminated;
                if let Ok(entries) = m.parse_body_with(args) {
                    let handles = ["api_that", "api_transport"];
                    if (1..=handles.len()).contains(&entries.len())
                        && entries.iter().enumerate().all(|(i, entry)| {
                            let Expr::Call(call) = entry else {
                                return false;
                            };
                            path(
                                &call.func,
                                "flutter_rust_bridge::for_generated::LockableOrderInfo::new",
                            ) && call.args.len() == 3
                                && text(&call.args[0]) == format!("&{}", handles[i])
                                && text(&call.args[1]) == i.to_string()
                                && text(&call.args[2]) == "false"
                        })
                    {
                        return;
                    }
                }
            }
        }
        self.macros = true;
    }
}
fn uses<'a>(variable: &'a str, target: &'a str, opaque_method: bool, b: &syn::Block) -> Uses<'a> {
    let mut u = Uses {
        variable,
        target,
        references: 0,
        bindings: 0,
        calls: vec![],
        macros: false,
        opaque_method,
    };
    u.visit_block(b);
    u
}
struct Edit {
    span: Span,
    replacement: String,
}
fn offset(source: &str, p: proc_macro2::LineColumn) -> usize {
    source
        .split_inclusive('\n')
        .take(p.line - 1)
        .map(str::len)
        .sum::<usize>()
        + p.column
}
fn apply(source: &str, mut edits: Vec<Edit>) -> String {
    edits.sort_by_key(|e| std::cmp::Reverse(offset(source, e.span.start())));
    let mut output = source.to_owned();
    for e in edits {
        output.replace_range(
            offset(source, e.span.start())..offset(source, e.span.end()),
            &e.replacement,
        );
    }
    output
}
fn inspect(source: &str, guarded: bool) -> Result<Vec<Edit>> {
    let file = syn::parse_file(source).map_err(|e| format!("Invalid Rust: {e}"))?;
    let mut edits = vec![];
    for input in inputs() {
        let name = format!(
            "wire__crate__api__{}__{}_impl",
            input.namespace,
            input.name.replace("::", "_")
        );
        let functions: Vec<_> = file
            .items
            .iter()
            .filter_map(|i| match i {
                Item::Fn(f) if f.sig.ident == name => Some(f),
                _ => None,
            })
            .collect();
        need(
            functions.len() == 1,
            format!("Expected one wire function: {name}"),
        )?;
        let f = functions[0];
        need(
            f.block.stmts.len() == 1,
            format!("Unexpected wire body: {name}"),
        )?;
        let wrap = match last_expr(&f.block)? {
            Expr::MethodCall(m)
                if m.method
                    == if input.normal {
                        "wrap_normal"
                    } else {
                        "wrap_async"
                    } =>
            {
                m
            }
            _ => return Err(format!("Expected wrap_async: {name}")),
        };
        let codec = wrap
            .turbofish
            .as_ref()
            .and_then(|g| g.args.first())
            .map(text);
        need(
            codec.as_deref() == Some("flutter_rust_bridge::for_generated::SseCodec"),
            format!("Unexpected codec: {name}"),
        )?;
        let prepare = match wrap.args.last() {
            Some(Expr::Closure(c))
                if c.capture.is_some() && c.asyncness.is_none() && c.inputs.is_empty() =>
            {
                c
            }
            _ => return Err(format!("Expected prepare closure: {name}")),
        };
        let prepare_block = block(&prepare.body)?;
        let queue = match last_expr(prepare_block)? {
            Expr::Closure(c)
                if c.capture.is_some()
                    && c.asyncness.is_none()
                    && c.inputs.len() == 1
                    && text(&c.inputs[0]) == "context" =>
            {
                c
            }
            _ => return Err(format!("Expected queued async closure: {name}")),
        };
        let queue_block = match &*queue.body {
            Expr::Async(a) if !input.normal && a.capture.is_some() => &a.block,
            Expr::Block(b) if input.normal => &b.block,
            _ => return Err(format!("Expected owned async body: {name}")),
        };
        let variable = format!("api_{}", input.parameter);
        let target = format!("crate::api::{}::{}", input.namespace, input.name);
        let method = input.name.contains("::");
        let all = uses(&variable, &target, method, prepare_block);
        let queued = uses(&variable, &target, method, queue_block);
        need(
            !all.macros
                && all.bindings == 1
                && all.references == 1
                && queued.references == 1
                && all.calls.len() == 1
                && queued.calls.len() == 1,
            format!("Secret must transfer only inside queued factory call: {name}"),
        )?;
        let locals: Vec<_> = prepare_block
            .stmts
            .iter()
            .filter_map(|s| match s {
                Stmt::Local(l) if matches!(&l.pat, Pat::Ident(p) if p.ident == variable) => Some(l),
                _ => None,
            })
            .collect();
        need(
            locals.len() == 1,
            format!("Missing prepare-stage input: {name}"),
        )?;
        let local = locals[0];
        let pat = match &local.pat {
            Pat::Ident(p) => p,
            _ => unreachable!(),
        };
        need(
            pat.by_ref.is_none() && pat.subpat.is_none() && pat.mutability.is_some() == guarded,
            format!("Unexpected input binding: {name}"),
        )?;
        let init = local
            .init
            .as_ref()
            .ok_or_else(|| format!("Missing decoder: {name}"))?;
        let decoder = format!("<{}>::sse_decode(&mutdeserializer)", input.rust_type);
        let expected = if guarded {
            format!("zeroize::Zeroizing::new({decoder})")
        } else {
            decoder
        };
        need(
            text(&init.expr) == expected && init.diverge.is_none(),
            format!("Unexpected decoded input: {name}"),
        )?;
        let call = &queued.calls[0];
        let arg = call
            .args
            .iter()
            .nth(input.index)
            .ok_or_else(|| format!("Missing factory argument: {name}"))?;
        let expected_arg = if guarded {
            format!("std::mem::take(&mut*{variable})")
        } else {
            variable.clone()
        };
        need(
            text(arg) == expected_arg,
            format!("Unexpected ownership transfer: {name}"),
        )?;
        if !guarded {
            edits.push(Edit { span: local.span(), replacement: format!("let mut {variable} = zeroize::Zeroizing::new(<{}>::sse_decode(&mut deserializer));", input.rust_type) });
            edits.push(Edit {
                span: arg.span(),
                replacement: format!("std::mem::take(&mut *{variable})"),
            });
        }
    }
    Ok(edits)
}
/// Validate actual AST nodes, ignoring comments and strings.
pub fn check(source: &str) -> Result<()> {
    inspect(source, true).map(|_| ())
}
/// Validate raw generation before editing; leave every unrelated byte untouched.
pub fn guard(source: &str) -> Result<String> {
    let output = apply(source, inspect(source, false)?);
    check(&output)?;
    Ok(output)
}
/// Project only registered future-factory signatures in cargo-expand inspection text.
pub fn project(source: &str) -> Result<String> {
    let file = syn::parse_file(source).map_err(|e| format!("Invalid expanded Rust: {e}"))?;
    let mut edits = vec![];
    for input in inputs() {
        let mut items = file.items.as_slice();
        for namespace in ["api", input.namespace.as_str()] {
            let modules: Vec<_> = items
                .iter()
                .filter_map(|i| match i {
                    Item::Mod(m) if m.ident == namespace => Some(m),
                    _ => None,
                })
                .collect();
            need(
                modules.len() == 1,
                format!("Expected one inline API module: {namespace}"),
            )?;
            items = &modules[0]
                .content
                .as_ref()
                .ok_or_else(|| format!("Unexpanded API module: {namespace}"))?
                .1;
        }
        let mut found = vec![];
        if let Some((owner, method)) = input.name.split_once("::") {
            need(input.normal, "Expected synchronous method")?;
            for item in items {
                let Item::Impl(imp) = item else { continue };
                if imp.trait_.is_some() || text(&imp.self_ty) != owner {
                    continue;
                }
                for member in &imp.items {
                    if let syn::ImplItem::Fn(f) = member {
                        if f.sig.ident == method && f.sig.receiver().is_some() {
                            found.push((&f.vis, &f.sig));
                        }
                    }
                }
            }
        } else {
            for item in items {
                if let Item::Fn(f) = item {
                    if f.sig.ident == input.name {
                        found.push((&f.vis, &f.sig));
                    }
                }
            }
        }
        need(
            found.len() == 1,
            format!("Expected one API function: {}", input.name),
        )?;
        let (vis, sig) = found[0];
        need(
            matches!(vis, syn::Visibility::Public(_)) && sig.asyncness.is_none(),
            format!("Expected public synchronous factory: {}", input.name),
        )?;
        let param = sig
            .inputs
            .iter()
            .find_map(|arg| match arg {
                syn::FnArg::Typed(p) if text(&p.pat) == input.parameter => Some(p),
                _ => None,
            })
            .ok_or_else(|| format!("Missing factory input: {}", input.name))?;
        need(
            text(&param.ty) == input.rust_type,
            format!("Unexpected factory type: {}", input.name),
        )?;
        if input.normal {
            continue;
        }
        let result = match &sig.output {
            syn::ReturnType::Type(_, ty) => match &**ty {
                syn::Type::ImplTrait(t) if t.bounds.len() == 1 => match t.bounds.first().unwrap() {
                    syn::TypeParamBound::Trait(t)
                        if t.path.segments.len() == 3
                            && t.path
                                .segments
                                .iter()
                                .map(|s| s.ident.to_string())
                                .collect::<Vec<_>>()
                                == ["std", "future", "Future"] =>
                    {
                        match &t.path.segments.last().unwrap().arguments {
                            syn::PathArguments::AngleBracketed(a) if a.args.len() == 1 => {
                                match a.args.first().unwrap() {
                                    syn::GenericArgument::AssocType(a) if a.ident == "Output" => {
                                        a.ty.clone()
                                    }
                                    _ => return Err("Expected Future Output".into()),
                                }
                            }
                            _ => return Err("Expected Future Output".into()),
                        }
                    }
                    _ => return Err("Expected std::future::Future".into()),
                },
                _ => return Err("Expected owned future return".into()),
            },
            _ => return Err("Expected owned future return".into()),
        };
        let mut signature = sig.clone();
        signature.asyncness = Some(Default::default());
        signature.output = syn::parse_quote!(-> #result);
        edits.push(Edit {
            span: sig.span(),
            replacement: signature.to_token_stream().to_string(),
        });
    }
    Ok(apply(source, edits))
}
