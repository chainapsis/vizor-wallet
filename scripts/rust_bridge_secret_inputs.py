#!/usr/bin/env python3
"""Keep primitive FRB inputs guarded without exporting Rust secret-owner types.

FRB 2.11.1 recognizes `async fn`, but not a synchronous function returning an
owned future. Project only those five signatures in cargo-expand's inspection
text. After generation, protect their decoded inputs before async capture and
transfer each buffer into the synchronous future factory at the call site.
Neither projection nor guarding changes the Dart API, wire format, or executor.
"""

import argparse
from pathlib import Path
import re
import sys


# This list is intentionally closed. Signature or generator drift must fail.
INPUTS = (
    ("voting", "precompute_delegation_proof", "stored_hotkey_secret", "Vec<u8>"),
    ("voting", "build_keystone_delegation_requests", "stored_hotkey_secret", "Vec<u8>"),
    ("voting", "recover_rejected_ledger_delegation", "stored_hotkey_secret", "Vec<u8>"),
    ("sync", "complete_orchard_migration_denominations_pczt", "password", "String"),
    ("sync", "complete_orchard_migration_single_qr_pczt", "password", "String"),
)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def project_future_factories(source):
    for _, name, parameter, rust_type in INPUTS:
        pattern = re.compile(r"\bpub fn " + name + r"\([^{}]*?\{", re.DOTALL)
        matches = list(pattern.finditer(source))
        require(len(matches) == 1, f"Expected one future factory: {name}")
        match = matches[0]
        header = match[0][:-1].rstrip()
        require(
            re.search(r"\b" + parameter + r"\s*:\s*" + re.escape(rust_type) + r"\s*[,)]", header),
            f"Unexpected input type: {name}",
        )
        result = re.search(
            r"->\s*impl\s+std::future::Future\s*<\s*Output\s*=\s*(.+)>\s*$",
            header,
            re.DOTALL,
        )
        require(result is not None, f"Expected an owned future result: {name}")
        projected = header[:result.start()] + "-> " + result[1].rstrip() + " {"
        projected = projected.replace("pub fn ", "pub async fn ", 1)
        source = source[:match.start()] + projected + source[match.end():]
    return source


def wire_block(source, namespace, name):
    start = source.index(f"fn wire__crate__api__{namespace}__{name}_impl(")
    end = source.index("\nfn ", start)
    return start, end, source[start:end]


def guard_generated_inputs(source):
    for namespace, name, parameter, rust_type in INPUTS:
        start, end, block = wire_block(source, namespace, name)
        variable = "api_" + parameter
        decode = rf"<{re.escape(rust_type)}>::sse_decode\(&mut deserializer\)"
        declaration = re.compile(rf"let {variable}\s*=\s*({decode});")
        matches = list(declaration.finditer(block))
        require(len(matches) == 1, f"Unexpected decoded input: {name}")
        require(
            matches[0].start() < block.index("move |context| async move"),
            f"Input is decoded after async capture: {name}",
        )
        block = declaration.sub(
            lambda m: f"let mut {variable} = zeroize::Zeroizing::new({m[1]});", block
        )
        argument = re.compile(rf"(?m)^(\s*){variable},$")
        require(len(argument.findall(block)) == 1, f"Unexpected call argument: {name}")
        block = argument.sub(
            lambda m: m[1] + f"std::mem::take(&mut *{variable}),", block
        )
        source = source[:start] + block + source[end:]
    check_generated_inputs(source)
    return source


def check_generated_inputs(source):
    for namespace, name, parameter, rust_type in INPUTS:
        _, _, block = wire_block(source, namespace, name)
        compact = re.sub(r"\s+", "", block)
        variable = "api_" + parameter
        guarded = (
            f"letmut{variable}=zeroize::Zeroizing::new("
            f"<{rust_type}>::sse_decode(&mutdeserializer));"
        )
        require(compact.count(guarded) == 1, f"Input is not guarded: {name}")
        require(
            compact.index(guarded) < compact.index("move|context|asyncmove"),
            f"Input guard follows async capture: {name}",
        )
        require(
            compact.count(f"std::mem::take(&mut*{variable}),") == 1,
            f"Missing ownership transfer to future factory: {name}",
        )
        require("::SseCodec," in compact, f"Unexpected wire codec: {name}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("project", "guard", "check"))
    parser.add_argument("path", nargs="?", type=Path)
    args = parser.parse_args()
    try:
        if args.mode == "project":
            require(args.path is None, "Projection reads stdin")
            sys.stdout.write(project_future_factories(sys.stdin.read()))
        else:
            require(args.path is not None, "Generated Rust path is required")
            source = args.path.read_text()
            if args.mode == "guard":
                # Validate every boundary before replacing the generated file.
                args.path.write_text(guard_generated_inputs(source))
            else:
                check_generated_inputs(source)
    except (ValueError, IndexError) as error:
        parser.exit(1, f"Rust bridge secret-input validation failed: {error}\n")


if __name__ == "__main__":
    main()
