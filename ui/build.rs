use std::env;
use std::fs;
use std::io::Write;
use std::path::PathBuf;

const RUNTIME_FILES: &[&str] = &[
    "main.exe",
    "libcangjie-runtime.dll",
    "libboundscheck.dll",
    "libcangjie-std-core.dll",
    "libcangjie-std-collection.dll",
    "libcangjie-std-convert.dll",
    "libcangjie-std-math.dll",
    "libstdx.encoding.json.dll",
    "libstdx.encoding.base64.dll",
    "libstdx.serialization.serialization.dll",
];

fn main() {
    let manifest_dir = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap());
    let bin_dir = manifest_dir
        .parent()
        .unwrap()
        .join("target")
        .join("windows-local")
        .join("release")
        .join("bin");

    let mut hash: u64 = 0xcbf29ce484222325;
    let out_dir = PathBuf::from(env::var("OUT_DIR").unwrap());
    let mut out = fs::File::create(out_dir.join("embedded_runtime.rs")).unwrap();

    writeln!(out, "pub const EMBEDDED_FILES: &[(&str, &[u8])] = &[").unwrap();
    for name in RUNTIME_FILES {
        let path = bin_dir.join(name);
        println!("cargo:rerun-if-changed={}", path.display());
        let bytes = fs::read(&path).unwrap_or_else(|e| {
            panic!("Missing {} for single-exe bundling: {e}", path.display())
        });
        for &b in &bytes {
            hash ^= b as u64;
            hash = hash.wrapping_mul(0x100000001b3);
        }
        let escaped = path.to_string_lossy().replace('\\', "\\\\");
        writeln!(out, "    (\"{name}\", include_bytes!(\"{escaped}\")),").unwrap();
    }
    writeln!(out, "];").unwrap();
    writeln!(out, "pub const EMBEDDED_HASH: &str = \"{hash:016x}\";").unwrap();
}
